// SPDX-License-Identifier: Apache-2.0
// A broker without an API for orders: the app prepares the order (what to type, the estimated
// costs and tax), opens the broker's website, and you place it there yourself. When it has
// executed, you record the price and fees, and the app books it. MeDirect is a preset.
import Foundation

public struct TicketBroker: Broker {
    public let id: String
    public let displayName: String
    public let url: URL?
    public let dayOnly: Bool
    public let needsISIN: Bool

    public var capabilities: BrokerCapabilities {
        BrokerCapabilities(placesOrders: false, durations: dayOnly ? [.day] : OrderDuration.allCases,
                           canCancel: true, needsISIN: needsISIN, fractional: false)
    }

    public init(config: BrokerConfiguration, settings: ProviderSettings) {
        id = config.id
        displayName = config.name
        url = settings["url"].flatMap { URL(string: $0.contains("://") ? $0 : "https://" + $0) }
        dayOnly = settings["dayOnly"] == "1"
        needsISIN = settings["needsISIN"] == "1"
    }

    public static let medirect = BrokerConfiguration(
        id: "medirect", kind: BrokerRegistry.ticket, name: "MeDirect",
        values: ["url": "https://www.medirect.be/", "dayOnly": "1", "needsISIN": "1", "tariffID": BrokerTariff.medirect.id])

    public static var kind: BrokerKind {
        BrokerKind(
            id: BrokerRegistry.ticket, name: "Order ticket (you place it)",
            summary: "For brokers without an API for orders: the app prepares the order and opens the broker's website; you place it there and record the execution.",
            fields: [ProviderField(key: "url", label: "Website", placeholder: "https://…", optional: true)],
            choices: ["dayOnly": [.init("", "Day and good-till-cancelled orders"), .init("1", "Day orders only")],
                      "needsISIN": [.init("", "By symbol or ISIN"), .init("1", "By ISIN")]],
            presets: [medirect],
            choiceLabels: ["dayOnly": "Orders", "needsISIN": "Finds instruments"]
        ) { c, s, _ in TicketBroker(config: c, settings: s) }
    }

    public func testConnection() async throws -> String {
        url.map { "Orders are placed by you at \($0.host() ?? $0.absoluteString)." } ?? "Orders are placed by you at the broker."
    }

    public func accounts() async throws -> [BrokerAccount] { [] }

    public func find(_ instrument: Instrument, isin: String?) async throws -> [BrokerInstrument] {
        [BrokerInstrument(ref: isin ?? instrument.id, symbol: instrument.symbol, name: instrument.name,
                          exchange: instrument.exchange, currency: instrument.currency)]
    }

    public func check(_ r: OrderRequest) async throws -> OrderCheck {
        var m: [String] = []
        if needsISIN && (r.isin ?? "").isEmpty { m.append("\(displayName) finds instruments by ISIN: enter it above.") }
        return OrderCheck(ok: m.isEmpty, fees: r.estimatedFees, messages: m)
    }

    public func place(_ r: OrderRequest, reference: String) async throws -> OrderUpdate {
        guard r.quantity > 0 else { throw BrokerError.rejected("the quantity must be more than 0") }
        if needsISIN && (r.isin ?? "").isEmpty { throw BrokerError.rejected("\(displayName) needs the ISIN") }
        return OrderUpdate(status: .ticket)
    }

    /// Nothing to ask: you record what happened.
    public func update(_ o: BrokerOrder) async throws -> OrderUpdate {
        OrderUpdate(status: o.status, brokerOrderID: o.brokerOrderID, filledQuantity: o.filledQuantity, averagePrice: o.averagePrice, fees: o.fees)
    }

    /// Only the ticket here closes: an order placed at the broker is cancelled there.
    public func cancel(_ o: BrokerOrder) async throws -> OrderUpdate? {
        OrderUpdate(status: o.fills.isEmpty ? .cancelled : .filled, brokerOrderID: o.brokerOrderID, filledQuantity: o.filledQuantity,
                    averagePrice: o.averagePrice, fees: o.fees)
    }

    public func ticket(_ r: OrderRequest) -> OrderTicket? {
        let i = r.instrument
        let ccy = i.currency.isEmpty ? "" : " " + i.currency
        var lines: [OrderTicket.Line] = [
            .init("Order", r.side.rawValue),
            .init("Instrument", i.name.isEmpty ? i.symbol : "\(i.name) (\(i.symbol))"),
        ]
        if let isin = r.isin, !isin.isEmpty { lines.append(.init("ISIN", isin)) }
        let venue = Venue.of(i.symbol)
        lines.append(.init("Exchange", venue == .other ? (i.exchange.isEmpty ? "—" : i.exchange) : venue.rawValue))
        lines.append(.init("Quantity", r.quantity.formatted(.number.precision(.fractionLength(0...6)))))
        lines.append(.init("Order type", r.type.label))
        if r.type == .limit, let l = r.limitPrice {
            lines.append(.init("Limit price", l.formatted(.number.precision(.fractionLength(0...6))) + ccy))
        }
        lines.append(.init("Validity", r.duration.label))
        var notes = ["Check every field on \(displayName)'s order screen before you confirm: it is the order that counts."]
        if dayOnly && r.type == .limit { notes.append("\(displayName) limit orders end at the close of the trading day.") }
        return OrderTicket(lines: lines, url: url, notes: notes)
    }
}
