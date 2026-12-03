// SPDX-License-Identifier: Apache-2.0
// What an order really costs: broker commission, Belgian stock exchange tax (TOB), currency
// conversion and an assumed spread. Tariffs are data, so they can be edited when a broker
// changes its prices; the built-in ones say where their figures came from.
import Foundation

/// Where an order executes; brokers price venues differently.
public enum Venue: String, Codable, CaseIterable, Identifiable, Sendable, CodingKeyRepresentable {
    case euronextBrussels = "Euronext Brussels"
    case euronextAmsterdamParis = "Euronext Amsterdam / Paris"
    case xetra = "Xetra"
    case london = "London"
    case other = "Other"
    public var id: String { rawValue }

    /// From a provider symbol suffix (EODHD style: .BR, .AS, .PA, .XETRA, .LSE).
    public static func of(_ symbol: String) -> Venue {
        switch symbol.split(separator: ".").last.map({ String($0).uppercased() }) ?? "" {
        case "BR": .euronextBrussels
        case "AS", "PA": .euronextAmsterdamParis
        case "XETRA", "DE", "F": .xetra
        case "LSE", "L": .london
        default: .other
        }
    }
}

/// One step of a tariff: applies to orders up to `upTo` (nil = no limit).
/// Fee = fixed + perBlock × ⌈amount / blockSize⌉ (perBlock 0 = flat fee), + percent of amount.
public struct CommissionTier: Codable, Hashable, Sendable {
    public var upTo: Double?
    public var fixed: Double
    public var perBlock: Double
    public var blockSize: Double
    public var percent: Double
    /// The least the tier costs (e.g. 0.08% with at least €2). nil = no minimum.
    public var minimum: Double?

    public init(upTo: Double?, fixed: Double = 0, perBlock: Double = 0, blockSize: Double = 10_000, percent: Double = 0,
                minimum: Double? = nil) {
        self.upTo = upTo
        self.fixed = fixed
        self.perBlock = perBlock
        self.blockSize = blockSize
        self.percent = percent
        self.minimum = minimum
    }

    func fee(_ amount: Double) -> Double {
        let blocks = perBlock > 0 && blockSize > 0 ? (amount / blockSize).rounded(.up) : 0
        return max(minimum ?? 0, fixed + perBlock * blocks + amount * percent / 100)
    }
}

/// A bank or broker where you buy or keep investments, with its price sheet. This one list is
/// what every part of the app offers: cost estimates, the plan, order tickets and connections,
/// and the bank each transaction belongs to.
public struct BrokerTariff: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// Where you place orders yourself (an order ticket opens it).
    public var website: String?
    /// Venues the broker offers. A venue that is missing is "not offered / unknown".
    public var venues: [Venue: [CommissionTier]]
    /// Currency conversion fee in percent of the amount, for listings not in EUR. nil = unknown.
    public var fxFeePercent: Double?
    public var withholdsTaxes: Bool
    public var note: String
    public var source: String

    public init(id: String = UUID().uuidString, name: String, venues: [Venue: [CommissionTier]],
                fxFeePercent: Double? = nil, withholdsTaxes: Bool = true, note: String = "", source: String = "",
                website: String? = nil) {
        self.id = id
        self.name = name
        self.website = website
        self.venues = venues
        self.fxFeePercent = fxFeePercent
        self.withholdsTaxes = withholdsTaxes
        self.note = note
        self.source = source
    }

    /// nil when the tariff has no prices for the venue.
    public func commission(_ amount: Double, venue: Venue) -> Double? {
        guard let tiers = venues[venue] ?? venues[.other], !tiers.isEmpty else { return nil }
        let tier = tiers.first { ($0.upTo ?? .infinity) >= amount } ?? tiers.last!
        return tier.fee(amount)
    }

    // MARK: built-ins (from the 2026 research in this project; verify against the broker's sheet)

    public static var rebel: BrokerTariff {
        func euronext(_ midTier: Double) -> [CommissionTier] {
            [CommissionTier(upTo: 250, fixed: 1), CommissionTier(upTo: 1_000, fixed: 2),
             CommissionTier(upTo: 2_500, fixed: midTier), CommissionTier(upTo: nil, perBlock: 10, blockSize: 10_000)]
        }
        return BrokerTariff(
            id: "rebel", name: "Belfius Re=Bel",
            venues: [.euronextBrussels: euronext(3), .euronextAmsterdamParis: euronext(6),
                     .xetra: [CommissionTier(upTo: nil, fixed: 15)]],
            fxFeePercent: nil, withholdsTaxes: true,
            note: "Tracker tariff: €1 to €250, €2 to €1,000, €3 (Brussels) or €6 (Amsterdam/Paris) to €2,500, "
                + "then €10 per €10,000 block. Xetra is about €12–15 (€15 used). A new tariff sheet applies from 7 Dec 2026.",
            source: "https://www.belfius.be/site/retail/nl/rebel/tarief", website: "https://www.belfius.be/rebel")
    }

    public static var medirect: BrokerTariff {
        BrokerTariff(
            id: "medirect", name: "MeDirect",
            venues: [.other: [CommissionTier(upTo: nil)]],
            fxFeePercent: nil, withholdsTaxes: true,
            note: "0% commission on every ETF order on every exchange since August 2025. "
                + "Moving a position out costs €50 plus third-party costs.",
            source: "https://www.test-aankoop.be/invest/beleggen/etf/artikels/2025/08/medirect-etf-0-commissie",
            website: "https://www.medirect.be/")
    }

    public static var saxo: BrokerTariff {
        BrokerTariff(
            id: "saxo", name: "Saxo Bank",
            venues: [.euronextBrussels: [CommissionTier(upTo: nil, percent: 0.08, minimum: 2)],
                     .euronextAmsterdamParis: [CommissionTier(upTo: nil, percent: 0.08, minimum: 2)],
                     .xetra: [CommissionTier(upTo: nil, percent: 0.08, minimum: 3)]],
            fxFeePercent: 0.25, withholdsTaxes: true,
            note: "Classic tier, ETFs: 0.08% of the amount, at least about €2 on Euronext and €3 on Xetra; "
                + "0.25% currency conversion. Lower in the Platinum and VIP tiers. Check Saxo's current sheet.",
            source: "https://www.home.saxo/nl-be/rates-and-conditions/etf/commissions",
            website: "https://www.home.saxo/nl-be")
    }

    public static var builtIns: [BrokerTariff] { [rebel, medirect, saxo] }
    /// Built in after the first versions: added to older files once.
    public static let addedLater: Set<String> = ["saxo"]
    /// Always in the list and can't be removed: MeDirect, the main Belgian budget broker.
    public static let alwaysPresent: Set<String> = ["medirect"]
}

/// Belgian stock exchange tax (taks op de beursverrichtingen) per transaction, buy and sell alike.
public enum TOBCategory: String, Codable, CaseIterable, Identifiable, Sendable {
    case eea = "0.12% — accumulating, EEA, not registered in Belgium"
    case belgianRegistered = "1.32% — accumulating, registered in Belgium"
    case nonEEA = "0.35% — fund outside the EEA"
    case standard = "0.35% — shares and distributing funds"
    public var id: String { rawValue }

    public var rate: Double {
        switch self {
        case .eea: 0.0012
        case .belgianRegistered: 0.0132
        case .nonEEA, .standard: 0.0035
        }
    }

    /// Maximum tax per transaction.
    public var cap: Double {
        switch self {
        case .eea: 1_300
        case .belgianRegistered: 4_000
        case .nonEEA, .standard: 1_600
        }
    }

    public func tax(_ amount: Double) -> Double { min(amount * rate, cap) }
}

/// What the user knows about an instrument for costs: its TOB class (and whether they checked it)
/// and the spread they expect to pay.
public struct InstrumentCostInfo: Codable, Hashable, Sendable {
    public var tob: TOBCategory
    public var tobVerified: Bool
    /// Assumed full bid–ask spread in percent; half of it is paid on each order.
    public var spreadPercent: Double
    /// The ISIN, for brokers that find instruments by it (nil in older files).
    public var isin: String?

    public init(tob: TOBCategory = .eea, tobVerified: Bool = false, spreadPercent: Double = 0.1, isin: String? = nil) {
        self.tob = tob
        self.tobVerified = tobVerified
        self.spreadPercent = spreadPercent
        self.isin = isin
    }
}

public enum OrderSide: String, Codable, CaseIterable, Identifiable, Sendable {
    case buy = "Buy", sell = "Sell"
    public var id: String { rawValue }
}

public struct OrderCost: Hashable, Sendable {
    public var commission: Double?
    public var tob: Double
    public var fx: Double?
    public var spread: Double
    public var notes: [String]

    /// Total of the parts that are known.
    public var total: Double { (commission ?? 0) + tob + (fx ?? 0) + spread }
    public var complete: Bool { commission != nil && fx != nil }
}

public enum CostCalculator {
    public static func cost(amount: Double, side: OrderSide, symbol: String, currency: String,
                            tariff: BrokerTariff, info: InstrumentCostInfo) -> OrderCost {
        let venue = Venue.of(symbol)
        var notes: [String] = []
        let commission = tariff.commission(amount, venue: venue)
        if commission == nil { notes.append("\(tariff.name) has no price for \(venue.rawValue) in its tariff") }
        let foreign = !currency.isEmpty && currency.uppercased() != "EUR"
        var fx: Double? = 0
        if foreign {
            if let pct = tariff.fxFeePercent { fx = amount * pct / 100 }
            else { fx = nil; notes.append("Listed in \(currency): set \(tariff.name)'s currency conversion fee to include it") }
        } else if currency.isEmpty {
            notes.append("Listing currency unknown: currency conversion not checked")
        }
        if !info.tobVerified { notes.append("TOB class not verified: check the ISIN in Curvo's TOB checker") }
        return OrderCost(commission: commission, tob: info.tob.tax(amount), fx: fx,
                         spread: amount * info.spreadPercent / 100 / 2, notes: notes)
    }
}
