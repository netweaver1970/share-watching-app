// SPDX-License-Identifier: Apache-2.0
// The broker contract. Every broker the app trades through implements `Broker`, so the order
// ticket, the order list and the portfolio bookkeeping work the same for all of them: a broker
// with an API (Saxo), one you place orders at yourself (a ticket, e.g. MeDirect) and the
// practice broker inside the app.
//
// To add a broker in Swift: implement `Broker`, then register a kind once at start-up:
//
//   BrokerRegistry.shared.register(BrokerKind(
//       id: "mybroker", name: "My broker",
//       fields: [ProviderField(key: "apiKey", label: "API key", secret: true)],
//       make: { config, settings, context in try MyBroker(config: config, settings: settings, context: context) }))
import Foundation

// Stored values are stable codes; `label` is what the screen shows (it may change freely).
public enum OrderType: String, Codable, CaseIterable, Identifiable, Sendable {
    case market, limit
    public var id: String { rawValue }
    public var label: String { self == .market ? "Market" : "Limit" }
}

public enum OrderDuration: String, Codable, CaseIterable, Identifiable, Sendable {
    case day, goodTillCancel = "gtc"
    public var id: String { rawValue }
    public var label: String { self == .day ? "Day" : "Good till cancelled" }
}

/// An instrument as the broker knows it. `ref` is the broker's own id (Saxo: "Uic:AssetType").
public struct BrokerInstrument: Codable, Hashable, Identifiable, Sendable {
    public var ref: String
    public var symbol: String
    public var name: String
    public var exchange: String
    public var currency: String
    public var id: String { ref }

    public init(ref: String, symbol: String, name: String = "", exchange: String = "", currency: String = "") {
        self.ref = ref
        self.symbol = symbol
        self.name = name
        self.exchange = exchange
        self.currency = currency
    }
}

/// What you want to trade. Quantity is in units; a limit price is in the listing's currency.
public struct OrderRequest: Codable, Hashable, Sendable {
    public var instrument: Instrument
    public var brokerInstrument: BrokerInstrument
    public var side: OrderSide
    public var quantity: Double
    public var type: OrderType
    public var limitPrice: Double?
    public var duration: OrderDuration
    public var accountID: String?
    public var isin: String?
    /// The app's estimate of the fees for the whole order, in the account currency (commission,
    /// stock exchange tax, currency conversion): used where the broker doesn't report its own.
    public var estimatedFees: Double?

    public init(instrument: Instrument, brokerInstrument: BrokerInstrument, side: OrderSide, quantity: Double,
                type: OrderType = .market, limitPrice: Double? = nil, duration: OrderDuration = .day,
                accountID: String? = nil, isin: String? = nil, estimatedFees: Double? = nil) {
        self.instrument = instrument
        self.brokerInstrument = brokerInstrument
        self.side = side
        self.quantity = quantity
        self.type = type
        self.limitPrice = limitPrice
        self.duration = duration
        self.accountID = accountID
        self.isin = isin
        self.estimatedFees = estimatedFees
    }

    /// A short description: "Buy 10 VWCE at market", "Sell 5 IWDA limit 92.5".
    public var summary: String {
        let q = quantity.formatted(.number.precision(.fractionLength(0...6)))
        let what = "\(side.rawValue) \(q) \(brokerInstrument.symbol.isEmpty ? instrument.symbol : brokerInstrument.symbol)"
        return type == .limit ? "\(what) limit \(limitPrice.map { $0.formatted(.number.precision(.fractionLength(0...6))) } ?? "?")" : "\(what) at market"
    }

    /// The broker's listing trades in another currency than the app's instrument.
    public var currencyDiffers: Bool {
        let a = brokerInstrument.currency.uppercased(), b = instrument.currency.uppercased()
        return !a.isEmpty && !b.isEmpty && a != b
    }
}

public enum OrderStatus: String, Codable, Sendable {
    /// A ticket you place at the broker yourself; you record the fill.
    case ticket
    case working
    case partiallyFilled = "partial"
    case filled
    case cancelled
    case rejected
    case expired
    /// The broker didn't say (a timeout, or a state the app doesn't know).
    case unknown

    public var isOpen: Bool { [.ticket, .working, .partiallyFilled, .unknown].contains(self) }

    public var label: String {
        switch self {
        case .ticket: "To place"
        case .working: "Working"
        case .partiallyFilled: "Partly filled"
        case .filled: "Filled"
        case .cancelled: "Cancelled"
        case .rejected: "Rejected"
        case .expired: "Expired"
        case .unknown: "Unknown"
        }
    }
}

/// Units executed at one price. Fees are in the account currency, like a trade's fees.
public struct OrderFill: Codable, Hashable, Sendable {
    public var date: Date
    public var quantity: Double
    public var price: Double
    public var fees: Double
    public init(date: Date, quantity: Double, price: Double, fees: Double) {
        self.date = date
        self.quantity = quantity
        self.price = price
        self.fees = fees
    }
}

/// What a broker says about an order: its state and what was executed so far, in total.
public struct OrderUpdate: Hashable, Sendable {
    public var status: OrderStatus
    public var brokerOrderID: String?
    public var filledQuantity: Double
    public var averagePrice: Double?
    /// Fees of everything filled so far; nil when the broker doesn't say.
    public var fees: Double?
    public var message: String?

    public init(status: OrderStatus, brokerOrderID: String? = nil, filledQuantity: Double = 0, averagePrice: Double? = nil,
                fees: Double? = nil, message: String? = nil) {
        self.status = status
        self.brokerOrderID = brokerOrderID
        self.filledQuantity = filledQuantity
        self.averagePrice = averagePrice
        self.fees = fees
        self.message = message
    }
}

/// An order as the app keeps it: the request, where it went and what came of it.
public struct BrokerOrder: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// The broker configuration it went through, and its name then.
    public var brokerID: String
    public var brokerName: String
    /// Placed with practice money (the practice broker, or a broker's test environment).
    public var practice: Bool
    public var request: OrderRequest
    public var brokerOrderID: String?
    public var status: OrderStatus
    public var created: Date
    public var updated: Date
    public var fills: [OrderFill]
    public var message: String?
    /// Portfolio trades booked from the fills.
    public var tradeIDs: [UUID]
    /// Whether fills go to the Portfolio: the broker's setting when the order was placed.
    public var book: Bool
    /// Taken off the list (it still counts for practice cash and holdings).
    public var hidden: Bool
    /// The device that placed it, and so follows it and books its fills (nil: the Mac). Only one
    /// device asks the broker, or two would each book the same fill.
    public var placedOn: String?

    public init(id: UUID = UUID(), brokerID: String, brokerName: String, practice: Bool, request: OrderRequest,
                brokerOrderID: String? = nil, status: OrderStatus, created: Date = .now, fills: [OrderFill] = [],
                message: String? = nil, tradeIDs: [UUID] = [], book: Bool = false, hidden: Bool = false) {
        self.book = book
        self.hidden = hidden
        self.id = id
        self.brokerID = brokerID
        self.brokerName = brokerName
        self.practice = practice
        self.request = request
        self.brokerOrderID = brokerOrderID
        self.status = status
        self.created = created
        self.updated = created
        self.fills = fills
        self.message = message
        self.tradeIDs = tradeIDs
    }

    enum CodingKeys: String, CodingKey {
        case id, brokerID, brokerName, practice, request, brokerOrderID, status, created, updated, fills, message, tradeIDs, book, hidden, placedOn
    }

    /// Tolerant: a status this version doesn't know reads as unknown, later fields as their defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        brokerID = try c.decode(String.self, forKey: .brokerID)
        brokerName = try c.decodeIfPresent(String.self, forKey: .brokerName) ?? ""
        practice = try c.decodeIfPresent(Bool.self, forKey: .practice) ?? false
        request = try c.decode(OrderRequest.self, forKey: .request)
        brokerOrderID = try c.decodeIfPresent(String.self, forKey: .brokerOrderID)
        status = (try? c.decodeIfPresent(OrderStatus.self, forKey: .status)) ?? .unknown
        created = try c.decodeIfPresent(Date.self, forKey: .created) ?? .now
        updated = try c.decodeIfPresent(Date.self, forKey: .updated) ?? created
        fills = (try? c.decodeIfPresent([OrderFill].self, forKey: .fills)) ?? []
        message = try c.decodeIfPresent(String.self, forKey: .message)
        tradeIDs = (try? c.decodeIfPresent([UUID].self, forKey: .tradeIDs)) ?? []
        book = try c.decodeIfPresent(Bool.self, forKey: .book) ?? false
        hidden = try c.decodeIfPresent(Bool.self, forKey: .hidden) ?? false
        placedOn = try c.decodeIfPresent(String.self, forKey: .placedOn)
    }

    public var filledQuantity: Double { fills.map(\.quantity).reduce(0, +) }
    public var fees: Double { fills.map(\.fees).reduce(0, +) }
    public var averagePrice: Double? {
        let q = filledQuantity
        return q > 0 ? fills.map { $0.quantity * $0.price }.reduce(0, +) / q : nil
    }
}

public struct BrokerAccount: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var currency: String
    /// Cash available, when the broker says.
    public var cash: Double?
    public init(id: String, name: String, currency: String, cash: Double? = nil) {
        self.id = id
        self.name = name
        self.currency = currency
        self.cash = cash
    }
}

/// The broker's check of an order before it is placed.
public struct OrderCheck: Hashable, Sendable {
    public var ok: Bool
    /// Cash the order needs, in the account currency, and the fees in it, when the broker says.
    public var estimatedCash: Double?
    public var fees: Double?
    public var messages: [String]
    public init(ok: Bool, estimatedCash: Double? = nil, fees: Double? = nil, messages: [String] = []) {
        self.ok = ok
        self.estimatedCash = estimatedCash
        self.fees = fees
        self.messages = messages
    }
}

/// The details to type into a broker's own order screen.
public struct OrderTicket: Hashable, Sendable {
    public struct Line: Hashable, Sendable {
        public var label: String
        public var value: String
        public init(_ label: String, _ value: String) { self.label = label; self.value = value }
    }
    public var lines: [Line]
    public var url: URL?
    public var notes: [String]
    public init(lines: [Line], url: URL? = nil, notes: [String] = []) {
        self.lines = lines
        self.url = url
        self.notes = notes
    }
    public var text: String { lines.map { "\($0.label): \($0.value)" }.joined(separator: "\n") }
}

public struct BrokerCapabilities: Hashable, Sendable {
    /// false: the app prepares a ticket that you place at the broker yourself.
    public var placesOrders: Bool
    public var orderTypes: [OrderType]
    public var durations: [OrderDuration]
    public var canCancel: Bool
    /// Practice money: nothing real is bought or sold.
    public var practice: Bool
    /// The broker finds instruments by ISIN only.
    public var needsISIN: Bool
    /// Units can be fractions.
    public var fractional: Bool

    public init(placesOrders: Bool, orderTypes: [OrderType] = OrderType.allCases, durations: [OrderDuration] = OrderDuration.allCases,
                canCancel: Bool = true, practice: Bool = false, needsISIN: Bool = false, fractional: Bool = false) {
        self.placesOrders = placesOrders
        self.orderTypes = orderTypes
        self.durations = durations
        self.canCancel = canCancel
        self.practice = practice
        self.needsISIN = needsISIN
        self.fractional = fractional
    }
}

public enum BrokerError: LocalizedError, Equatable, Sendable {
    case notSignedIn(String)
    case rejected(String)
    case unsupported(String)
    case noPrice(String)
    case notFound(String)
    case http(status: Int, message: String)
    case badResponse(String)

    /// Whether the broker may have taken the order even though this error came back (a timeout,
    /// a server error, an answer the app can't read): the order must then be checked, not resent.
    public static func outcomeUncertain(_ e: Error) -> Bool {
        guard let b = e as? BrokerError else { return true }
        switch b {
        case .http(let s, _): return s >= 500 || s == 0
        case .badResponse: return true
        default: return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .notSignedIn(let b): "Not signed in to \(b). Sign in under Settings → Brokers."
        case .rejected(let m): "The broker refused the order: \(m)"
        case .unsupported(let what): "Not supported by this broker: \(what)"
        case .noPrice(let s): "No price for \(s) yet: refresh the quotes and try again."
        case .notFound(let what): "Not found at the broker: \(what)"
        case .http(let s, let m): "HTTP \(s): \(m)"
        case .badResponse(let m): "Unexpected answer from the broker: \(m)"
        }
    }
}

/// What the app lends a broker: the Keychain, prices, the network and the clock.
public struct BrokerContext: Sendable {
    public var secrets: any SecretStore
    /// The latest price of an instrument, in its listing's currency.
    public var price: @Sendable (Instrument) async -> Double?
    public var fetch: HTTPFetcher
    public var now: @Sendable () -> Date

    public init(secrets: any SecretStore, price: @escaping @Sendable (Instrument) async -> Double? = { _ in nil },
                fetch: @escaping HTTPFetcher = HTTP.live, now: @escaping @Sendable () -> Date = { .now }) {
        self.secrets = secrets
        self.price = price
        self.fetch = fetch
        self.now = now
    }
}

public protocol Broker: Sendable {
    var id: String { get }
    var displayName: String { get }
    var capabilities: BrokerCapabilities { get }

    /// A cheap call proving the settings work; a short human-readable summary.
    func testConnection() async throws -> String
    func accounts() async throws -> [BrokerAccount]
    /// The broker's instruments matching one of the app's (by ISIN when given), best first.
    func find(_ instrument: Instrument, isin: String?) async throws -> [BrokerInstrument]
    /// The broker's check of an order without placing it.
    func check(_ request: OrderRequest) async throws -> OrderCheck
    /// Sends the order. `reference` is the app's id for it: brokers that can should send it along
    /// (and use it against duplicates), so an order whose answer got lost can be found again.
    func place(_ request: OrderRequest, reference: String) async throws -> OrderUpdate
    /// The order's state now (an order without a broker id is looked up by its reference, the app's id).
    func update(_ order: BrokerOrder) async throws -> OrderUpdate
    /// Asks to cancel. Returns the new state when it is known at once; nil when the broker
    /// confirms later (the order is followed until it does).
    func cancel(_ order: BrokerOrder) async throws -> OrderUpdate?
    /// For brokers you place orders at yourself: what to type there.
    func ticket(_ request: OrderRequest) -> OrderTicket?
}

public extension Broker {
    func ticket(_ request: OrderRequest) -> OrderTicket? { nil }
    func check(_ request: OrderRequest) async throws -> OrderCheck { OrderCheck(ok: true) }
}

// MARK: configurations and kinds

/// A saved broker connection: its kind and non-secret values (secrets are in the Keychain).
public struct BrokerConfiguration: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var kind: String
    public var name: String
    public var values: [String: String]
    /// Book fills as Portfolio trades.
    public var addToPortfolio: Bool

    public init(id: String = UUID().uuidString, kind: String, name: String, values: [String: String] = [:], addToPortfolio: Bool = true) {
        self.id = id
        self.kind = kind
        self.name = name
        self.values = values
        self.addToPortfolio = addToPortfolio
    }

    /// The Keychain account of one of its secrets.
    public func secretAccount(_ key: String) -> String { "broker." + id + "." + key }

    /// The bank or broker (a BrokerTariff id) it trades at; nil for practice money that is no bank.
    public var bankID: String? {
        get { values["tariffID"] }
        set { values["tariffID"] = newValue }
    }
}

public struct BrokerKind: Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var fields: [ProviderField]
    /// Fields with a fixed set of values: key → (value, label).
    public var choices: [String: [Choice]]
    /// Secrets the broker keeps itself (a sign-in session): removed with the configuration.
    public var internalSecrets: [String]
    /// Ready-made configurations (MeDirect for the ticket kind).
    public var presets: [BrokerConfiguration]
    /// Offered only through its presets (Saxo: SIM or live), not as a blank configuration.
    public var presetsOnly: Bool
    /// The heading of each pick-list in `choices`, by key.
    public var choiceLabels: [String: String]
    /// Fields that must be filled in before signing in through the browser.
    public var signInRequires: [String]
    /// How to set it up, shown under its settings.
    public var help: BrokerHelp?
    public var make: @Sendable (BrokerConfiguration, ProviderSettings, BrokerContext) throws -> any Broker

    public struct Choice: Hashable, Sendable {
        public var value: String
        public var label: String
        public init(_ value: String, _ label: String) { self.value = value; self.label = label }
    }

    public init(id: String, name: String, summary: String = "", fields: [ProviderField], choices: [String: [Choice]] = [:],
                internalSecrets: [String] = [], presets: [BrokerConfiguration] = [], presetsOnly: Bool = false,
                choiceLabels: [String: String] = [:], signInRequires: [String] = [], help: BrokerHelp? = nil,
                make: @escaping @Sendable (BrokerConfiguration, ProviderSettings, BrokerContext) throws -> any Broker) {
        self.id = id
        self.name = name
        self.summary = summary
        self.fields = fields
        self.choices = choices
        self.internalSecrets = internalSecrets
        self.presets = presets
        self.presetsOnly = presetsOnly
        self.choiceLabels = choiceLabels
        self.signInRequires = signInRequires
        self.help = help
        self.make = make
    }

    /// The bank a configuration of this kind trades at when it doesn't say: for a kind offered only
    /// through its presets, the one they all share (a ticket can be for any bank, so it gets none).
    public var presetBankID: String? {
        guard presetsOnly else { return nil }
        let ids = Set(presets.compactMap(\.bankID))
        return ids.count == 1 ? ids.first : nil
    }
}

/// Setting-up steps for a kind of broker, written by the broker, shown by the settings page.
public struct BrokerHelp: Sendable {
    public var title: String
    public var steps: [String]
    public var link: URL?
    public var linkLabel: String
    public init(title: String, steps: [String], link: URL? = nil, linkLabel: String = "") {
        self.title = title
        self.steps = steps
        self.link = link
        self.linkLabel = linkLabel
    }
}

public final class BrokerRegistry: @unchecked Sendable {
    public static let shared = BrokerRegistry()
    private let lock = NSLock()
    private var kinds: [String: BrokerKind] = [:]
    private var order: [String] = []

    public static let practice = "practice", ticket = "ticket", saxo = "saxo"

    init() {
        register(SimulatedBroker.kind)
        register(TicketBroker.kind)
        register(SaxoBroker.kind)
    }

    public func register(_ kind: BrokerKind) {
        lock.lock(); defer { lock.unlock() }
        if kinds[kind.id] == nil { order.append(kind.id) }
        kinds[kind.id] = kind
    }

    public var allKinds: [BrokerKind] {
        lock.lock(); defer { lock.unlock() }
        return order.compactMap { kinds[$0] }
    }

    public func kind(_ id: String) -> BrokerKind? {
        lock.lock(); defer { lock.unlock() }
        return kinds[id]
    }

    /// Builds the broker, reading secret fields from the Keychain.
    public func make(_ config: BrokerConfiguration, context: BrokerContext) throws -> any Broker {
        guard let kind = kind(config.kind) else { throw BrokerError.unsupported("unknown broker kind \(config.kind)") }
        var values = config.values
        for f in kind.fields where f.secret {
            values[f.key] = context.secrets.get(account: config.secretAccount(f.key))
        }
        return try kind.make(config, ProviderSettings(values: values), context)
    }
}
