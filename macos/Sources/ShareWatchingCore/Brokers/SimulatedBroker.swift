// SPDX-License-Identifier: Apache-2.0
// The practice broker: orders fill against the app's own quotes with practice money, so the
// whole flow (ticket, check, order, fill, bookkeeping) can be tried without a real account.
// Market orders fill at once at the latest price; limit orders when the price reaches the
// limit; day orders end with the day. Fees are the app's estimate from the chosen tariff.
import Foundation

public struct SimulatedBroker: Broker {
    public let id: String
    public let displayName: String
    public let currency: String
    public let startingCash: Double
    let context: BrokerContext

    public var capabilities: BrokerCapabilities {
        BrokerCapabilities(placesOrders: true, practice: true, fractional: true)
    }

    public init(config: BrokerConfiguration, settings: ProviderSettings, context: BrokerContext) {
        id = config.id
        displayName = config.name
        currency = settings["currency"]?.uppercased() ?? "EUR"
        startingCash = settings["startingCash"].flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } ?? 10_000
        self.context = context
    }

    public static var kind: BrokerKind {
        BrokerKind(
            id: BrokerRegistry.practice, name: "Practice (in the app)",
            summary: "Practice money: orders fill against the app's own quotes. Nothing is bought or sold.",
            fields: [ProviderField(key: "startingCash", label: "Practice cash", placeholder: "10000", optional: true),
                     ProviderField(key: "currency", label: "Currency", placeholder: "EUR", optional: true)]
        ) { c, s, ctx in SimulatedBroker(config: c, settings: s, context: ctx) }
    }

    public func testConnection() async throws -> String {
        "Practice broker ready: \(currency) \(startingCash.formatted(.number.precision(.fractionLength(0...2)))) of practice cash."
    }

    public func accounts() async throws -> [BrokerAccount] {
        // The cash left depends on the orders, which the app keeps: it fills that in.
        [BrokerAccount(id: "practice", name: "Practice account", currency: currency)]
    }

    public func find(_ instrument: Instrument, isin: String?) async throws -> [BrokerInstrument] {
        [BrokerInstrument(ref: instrument.id, symbol: instrument.symbol, name: instrument.name,
                          exchange: instrument.exchange, currency: instrument.currency)]
    }

    public func check(_ r: OrderRequest) async throws -> OrderCheck {
        guard let p = await context.price(r.instrument) else { throw BrokerError.noPrice(r.instrument.symbol) }
        var messages: [String] = []
        if r.type == .limit, let l = r.limitPrice, !marketable(r, at: p) {
            let f = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...4))
            messages.append("The price is \(p.formatted(f)) now: the order waits until it reaches \(l.formatted(f)).")
        }
        let value = r.quantity * (r.type == .limit && !marketable(r, at: p) ? (r.limitPrice ?? p) : p)
        return OrderCheck(ok: true, estimatedCash: nil, fees: r.estimatedFees,
                          messages: messages + ["Practice order of about \(value.formatted(.number.precision(.fractionLength(2)))) \(r.instrument.currency)."])
    }

    public func place(_ r: OrderRequest, reference: String) async throws -> OrderUpdate {
        guard r.quantity > 0 else { throw BrokerError.rejected("the quantity must be more than 0") }
        if r.type == .limit, !(r.limitPrice.map { $0 > 0 } ?? false) { throw BrokerError.rejected("a limit order needs a limit price") }
        let ref = "P-" + String(UUID().uuidString.prefix(8))
        guard let p = await context.price(r.instrument) else {
            if r.type == .limit { return OrderUpdate(status: .working, brokerOrderID: ref) }
            throw BrokerError.noPrice(r.instrument.symbol)
        }
        return marketable(r, at: p) ? filled(r, at: p, ref: ref) : OrderUpdate(status: .working, brokerOrderID: ref)
    }

    public func update(_ o: BrokerOrder) async throws -> OrderUpdate {
        let current = OrderUpdate(status: o.status, brokerOrderID: o.brokerOrderID, filledQuantity: o.filledQuantity,
                                  averagePrice: o.averagePrice, fees: o.fees)
        guard o.status.isOpen else { return current }
        if o.request.duration == .day, let end = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: o.created)),
           context.now() >= end {
            var u = current
            u.status = .expired
            u.message = "Day order ended without reaching its limit."
            return u
        }
        guard let p = await context.price(o.request.instrument), marketable(o.request, at: p) else { return current }
        return filled(o.request, at: p, ref: o.brokerOrderID)
    }

    /// Practice orders cancel at once (units filled before stay filled).
    public func cancel(_ o: BrokerOrder) async throws -> OrderUpdate? {
        OrderUpdate(status: .cancelled, brokerOrderID: o.brokerOrderID, filledQuantity: o.filledQuantity, averagePrice: o.averagePrice, fees: o.fees)
    }

    /// A limit buy fills at or under its limit, a limit sell at or over it; a market order always.
    func marketable(_ r: OrderRequest, at price: Double) -> Bool {
        guard r.type == .limit, let l = r.limitPrice else { return true }
        return r.side == .buy ? price <= l : price >= l
    }

    func filled(_ r: OrderRequest, at price: Double, ref: String?) -> OrderUpdate {
        OrderUpdate(status: .filled, brokerOrderID: ref, filledQuantity: r.quantity, averagePrice: price,
                    fees: r.estimatedFees ?? 0, message: "Filled with practice money at the latest price.")
    }
}
