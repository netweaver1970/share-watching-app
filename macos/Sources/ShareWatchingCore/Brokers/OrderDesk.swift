// SPDX-License-Identifier: Apache-2.0
// Trading through brokers, shared by the Mac and the iPhone app: the brokers built from their
// configurations, checking an order, placing it (kept before it is sent, so a lost answer leaves
// an order to check, not one to send again), following open orders, cancelling, recording a
// ticket's execution and booking fills in the Portfolio. Everything goes through the `Broker`
// protocol, so the same code serves the practice broker, a ticket you place yourself and a
// broker with an API.
import Foundation
import Observation

public enum TradeError: LocalizedError {
    case invalid(String)
    public var errorDescription: String? {
        switch self { case .invalid(let m): m }
    }
}

/// What the desk needs from the app it serves: the data, the Keychain, prices and exchange
/// rates, and the Portfolio.
@MainActor
public protocol OrderDeskHost: AnyObject, Sendable {
    var data: AppData { get set }
    var secrets: any SecretStore { get }
    func latestPrice(_ inst: Instrument) -> Double?
    func latestQuote(_ id: String) -> Quote?
    func convert(_ amount: Double, from: String, to: String, on date: Date?) -> Double?
    func fxFactor(_ currency: String, on date: Date?) -> Double?
    /// The Portfolio's positions (what can be sold with real money).
    var portfolioPositions: [Position] { get }
    /// Each holding's value in the base currency (for what an order does to the mix).
    func holdingValues() -> [String: Double]
    /// The target weights in percent by Instrument.id (empty: none set).
    var effectiveTargets: [String: Double] { get }
}

@MainActor @Observable
public final class OrderDesk {
    @ObservationIgnored public weak var host: (any OrderDeskHost)?
    /// Brokers built from their configurations (rebuilt when one changes).
    @ObservationIgnored public var brokerInstances: [String: any Broker] = [:]
    /// The task that follows open orders.
    public var orderTask: Task<Void, Never>?
    /// An order on its way to a broker (one at a time), and when each open order was last asked about.
    public var placingOrder = false
    public var sendingOrder: UUID?
    @ObservationIgnored public var orderAsked: [UUID: Date] = [:]

    /// This device, for the orders it places and follows (nil: the Mac).
    public let device: String?

    public init(host: (any OrderDeskHost)? = nil, device: String? = nil) {
        self.host = host
        self.device = device
    }

    /// Whether this device follows an order: the one that placed it asks the broker and books its
    /// fills (two devices would each book the same fill).
    public func follows(_ o: BrokerOrder) -> Bool { o.placedOn == device }

    private var data: AppData {
        get { host?.data ?? AppData.initial }
        set { host?.data = newValue }
    }

    // MARK: brokers

    public func brokerConfig(_ id: String) -> BrokerConfiguration? { data.brokers.first { $0.id == id } }

    /// The broker the order ticket starts with.
    public var activeBroker: BrokerConfiguration? { data.activeBrokerID.flatMap(brokerConfig) ?? data.brokers.first }

    public func brokerContext() -> BrokerContext {
        guard let host else { return BrokerContext(secrets: MemorySecretStore()) }
        return BrokerContext(secrets: host.secrets, price: { [weak host] inst in await host?.latestPrice(inst) })
    }

    public func broker(_ id: String) throws -> any Broker {
        if let b = brokerInstances[id] { return b }
        guard let c = brokerConfig(id) else { throw BrokerError.unsupported("the broker was removed") }
        let b = try BrokerRegistry.shared.make(c, context: brokerContext())
        brokerInstances[id] = b
        return b
    }

    /// Forgets a built broker: the next use builds it again from its configuration.
    public func rebuild(_ id: String) { brokerInstances[id] = nil }

    /// Adds a broker configuration or changes one. The built broker is made again only when what
    /// it is built from changes (not for the Portfolio switch).
    public func updateBroker(_ c: BrokerConfiguration) {
        if let i = data.brokers.firstIndex(where: { $0.id == c.id }) {
            guard data.brokers[i] != c else { return }
            let old = data.brokers[i]
            data.brokers[i] = c
            if old.kind != c.kind || old.values != c.values || old.name != c.name { brokerInstances[c.id] = nil }
        } else {
            data.brokers.append(c)
            brokerInstances[c.id] = nil
        }
    }

    /// Adds a broker of a kind (or a preset); practice money is not booked in the Portfolio by default.
    @discardableResult
    public func addBroker(kind: String, preset: BrokerConfiguration? = nil) -> String {
        var c = preset ?? BrokerConfiguration(kind: kind, name: BrokerRegistry.shared.kind(kind)?.name ?? kind)
        // Every broker added from a preset gets its own id: the secrets and order history of one
        // removed earlier (orders stay as history under its id) don't attach to the new one.
        if preset != nil { c.id = UUID().uuidString }
        c.addToPortfolio = !isPractice(c)
        updateBroker(c)
        if data.activeBrokerID == nil { data.activeBrokerID = c.id }
        return c.id
    }

    /// Whether a configuration trades practice money (built to ask, as it depends on its settings).
    public func isPractice(_ c: BrokerConfiguration) -> Bool {
        (try? BrokerRegistry.shared.make(c, context: brokerContext()))?.capabilities.practice ?? true
    }

    /// The tariff the app estimates a broker's costs with.
    public func tariff(for c: BrokerConfiguration) -> BrokerTariff {
        data.bank(c.bankID) ?? data.activeTariff
    }

    private func convert(_ v: Double, from: String, to: String) -> Double? {
        host?.convert(v, from: from, to: to, on: nil)
    }

    /// The order's estimated costs: tiers in euro, so the amount is converted when it can be.
    public func estimate(_ inst: Instrument, side: OrderSide, quantity: Double, price: Double, broker c: BrokerConfiguration) -> OrderCost {
        let native = quantity * price
        let amount = inst.currency.isEmpty ? native : (convert(native, from: inst.currency, to: "EUR") ?? native)
        return CostCalculator.cost(amount: amount, side: side, symbol: inst.symbol, currency: inst.currency,
                                   tariff: tariff(for: c), info: data.costInfo(for: inst))
    }

    /// What to look at before an order (hours, spread, fees, the price against its year, what it
    /// does to your mix, and what you wrote last time).
    public func entryCheck(_ inst: Instrument, side: OrderSide, quantity: Double, price: Double?, broker c: BrokerConfiguration,
                           bars: [Bar], now: Date = .now) -> EntryCheck {
        var fees: Double?
        if let p = price, quantity > 0 {
            let cost = estimate(inst, side: side, quantity: quantity, price: p, broker: c)
            let native = quantity * p
            let amount = inst.currency.isEmpty ? native : (convert(native, from: inst.currency, to: "EUR") ?? native)
            if amount > 0 { fees = (cost.total - cost.spread) / amount * 100 }
        }
        let q = host?.latestQuote(inst.id)
        // Where the price stands is about the market price, not your limit.
        var check = EntryCheck.make(inst, price: q?.price ?? price, previousClose: q?.previousClose, bars: bars, now: now,
                                    spreadPercent: data.costInfo(for: inst).spreadPercent, feesPercent: fees, liveSpread: q?.spreadPercent)
        if let p = q?.price ?? price ?? bars.last?.close, let l = EntryCheck.decline(p, bars: bars, currency: inst.currency) {
            check.lines.append(l)
        }
        if let host, let p = price, quantity > 0 {
            let amount = quantity * p * (host.fxFactor(inst.currency, on: nil) ?? 1) * (side == .buy ? 1 : -1)
            let targets = host.effectiveTargets
            if let l = EntryCheck.allocation(id: inst.id, symbol: inst.symbol, values: host.holdingValues(), amount: amount,
                                             target: targets.isEmpty ? nil : targets[inst.id] ?? 0) {
                check.lines.append(l)
            }
        }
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
    public func sellable(_ inst: Instrument, broker c: BrokerConfiguration, practice: Bool) -> Double {
        let held = practice
            ? OrderBook.holdings(data.brokerOrders, broker: c.id)[inst.id] ?? 0
            : host?.portfolioPositions.first { $0.id == inst.id }?.quantity ?? 0
        return max(0, held - OrderBook.reserved(data.brokerOrders, broker: c.id, instrument: inst.id).units)
    }

    /// The practice broker's account currency.
    public static func practiceCurrency(_ c: BrokerConfiguration) -> String {
        (c.values["currency"]?.isEmpty == false ? c.values["currency"]! : "EUR").uppercased()
    }

    /// Practice cash left, in the broker's currency (nil when a rate is missing).
    public func practiceCash(_ c: BrokerConfiguration) -> Double? {
        let ccy = Self.practiceCurrency(c)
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
    public func validate(_ r: OrderRequest, broker c: BrokerConfiguration, capabilities caps: BrokerCapabilities) throws {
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
            let price = r.limitPrice ?? host?.latestPrice(r.instrument) ?? 0
            let ccy = Self.practiceCurrency(c)
            let need = (convert(r.quantity * price, from: r.instrument.currency, to: ccy) ?? r.quantity * price) + (r.estimatedFees ?? 0)
            if need > cash + 0.005 {
                let money = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(2))
                throw TradeError.invalid("Not enough practice cash: \(cash.formatted(money)) \(ccy) left, the order needs about \(need.formatted(money)).")
            }
        }
    }

    /// Places an order through a broker. The order is kept before it is sent, so an answer that
    /// gets lost (a timeout) leaves an order to check, not one to send again. One at a time.
    @discardableResult
    public func place(_ r: OrderRequest, via c: BrokerConfiguration) async throws -> BrokerOrder {
        guard !placingOrder else { throw TradeError.invalid("Another order is on its way: wait for its answer.") }
        let b = try broker(c.id)
        try validate(r, broker: c, capabilities: b.capabilities)
        placingOrder = true
        defer { placingOrder = false }
        var o = BrokerOrder(brokerID: c.id, brokerName: c.name, practice: b.capabilities.practice, request: r, status: .unknown,
                            message: "Sending to \(c.name)…", book: c.addToPortfolio)
        o.placedOn = device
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
    public func apply(_ u: OrderUpdate, to id: UUID) {
        guard let i = data.brokerOrders.firstIndex(where: { $0.id == id }) else { return }
        var cur = data.brokerOrders[i]
        let fills = OrderBook.apply(u, to: &cur, at: .now)
        if cur != data.brokerOrders[i] { data.brokerOrders[i] = cur }
        book(fills, order: id)
    }

    /// Books fills as Portfolio trades when the order was placed to be.
    public func book(_ fills: [OrderFill], order id: UUID) {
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
    public func shouldAsk(_ o: BrokerOrder, now: Date = .now) -> Bool {
        guard o.status.isOpen, o.status != .ticket, o.id != sendingOrder, follows(o) else { return false }
        guard o.status == .unknown else { return true }
        if now.timeIntervalSince(o.updated) > 86_400 { return false }
        return orderAsked[o.id].map { now.timeIntervalSince($0) >= 60 } ?? true
    }

    /// Asks the brokers about their open orders and books what filled.
    public func refreshOrders(force: Bool = false) async {
        for o in data.brokerOrders where force ? (o.status.isOpen && o.status != .ticket && o.id != sendingOrder && follows(o)) : shouldAsk(o) {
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
    public func watchOrders() {
        guard orderTask == nil else { return }
        orderTask = Task { [weak self] in
            while let self, self.followsOpenOrders {
                await self.refreshOrders()
                try? await Task.sleep(for: .seconds(10))
            }
            self?.orderTask = nil
        }
    }

    public var followsOpenOrders: Bool {
        let now = Date.now
        return data.brokerOrders.contains { o in
            o.status.isOpen && o.status != .ticket && follows(o) && !(o.status == .unknown && now.timeIntervalSince(o.updated) > 86_400)
                && (try? broker(o.brokerID))?.capabilities.placesOrders == true
        }
    }

    /// Cancels an order. The broker answers at once (a ticket, practice) or confirms later: then the
    /// order stays open, followed, until it says (a fill may still come first).
    public func cancelOrder(_ id: UUID) async throws {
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
    public func recordFill(_ fill: OrderFill, order id: UUID) {
        guard let i = data.brokerOrders.firstIndex(where: { $0.id == id }) else { return }
        var o = data.brokerOrders[i]
        OrderBook.record(fill, in: &o)
        if o.status == .filled { o.message = nil }
        data.brokerOrders[i] = o
        book([fill], order: id)
    }

    /// Takes a closed order off the list. It is kept hidden: practice cash and holdings come from
    /// the orders, and trades it booked stay in the Portfolio.
    public func removeOrder(_ id: UUID) {
        guard let i = data.brokerOrders.firstIndex(where: { $0.id == id }), !data.brokerOrders[i].status.isOpen else { return }
        data.brokerOrders[i].hidden = true
    }
}
