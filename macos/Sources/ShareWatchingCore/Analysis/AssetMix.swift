// SPDX-License-Identifier: Apache-2.0
// What each instrument holds (shares, bonds, gold, cash), the portfolio's split over those
// classes, and the risk profile that split amounts to. A rough guide from the split alone, not a
// suitability assessment by a bank.
import Foundation

public enum AssetClass: String, Codable, CaseIterable, Identifiable, Sendable {
    case shares = "Shares", bonds = "Bonds", gold = "Gold", cash = "Cash"
    public var id: String { rawValue }
}

/// An instrument's split over the asset classes, in percent.
public struct AssetMix: Codable, Hashable, Sendable {
    public var shares: Double
    public var bonds: Double
    public var gold: Double
    public var cash: Double

    public init(shares: Double = 0, bonds: Double = 0, gold: Double = 0, cash: Double = 0) {
        self.shares = shares
        self.bonds = bonds
        self.gold = gold
        self.cash = cash
    }

    public static func only(_ c: AssetClass) -> AssetMix {
        var m = AssetMix()
        m[c] = 100
        return m
    }

    public subscript(_ c: AssetClass) -> Double {
        get {
            switch c {
            case .shares: shares
            case .bonds: bonds
            case .gold: gold
            case .cash: cash
            }
        }
        set {
            switch c {
            case .shares: shares = newValue
            case .bonds: bonds = newValue
            case .gold: gold = newValue
            case .cash: cash = newValue
            }
        }
    }

    public var total: Double { AssetClass.allCases.map { max(0, self[$0]) }.reduce(0, +) }

    /// Fractions adding up to 1 (all shares when nothing is filled in).
    public var fractions: [AssetClass: Double] {
        let t = total
        guard t > 0 else { return [.shares: 1] }
        return Dictionary(uniqueKeysWithValues: AssetClass.allCases.map { ($0, max(0, self[$0]) / t) })
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shares = try c.decodeIfPresent(Double.self, forKey: .shares) ?? 0
        bonds = try c.decodeIfPresent(Double.self, forKey: .bonds) ?? 0
        gold = try c.decodeIfPresent(Double.self, forKey: .gold) ?? 0
        cash = try c.decodeIfPresent(Double.self, forKey: .cash) ?? 0
    }

    /// A first guess from the instrument's name and type; you correct it where it is wrong.
    public static func guess(_ inst: Instrument) -> AssetMix {
        if inst.isCash { return .only(.cash) }
        let text = " " + (inst.name + " " + inst.type).lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{N}%€\-]+"#, with: " ", options: .regularExpression) + " "
        /// Whole words or phrases only ("gold" is not "Goldman", "estr" not "Forestry").
        func has(_ words: [String]) -> Bool { words.contains { text.contains(" " + $0 + " ") } }
        func starts(_ stems: [String]) -> Bool { stems.contains { text.contains(" " + $0) } }
        // Mixed funds name their share of equities: "LifeStrategy 60% Equity".
        if let r = text.range(of: #"(\d{1,3})\s*%\s*(equity|equities|aandelen|actions|aktien)"#, options: .regularExpression) {
            let digits = text[r].prefix { $0.isNumber }
            if let p = Double(digits), p <= 100 { return AssetMix(shares: p, bonds: 100 - p) }
        }
        // A company's shares stay shares, whatever its name (Barrick Gold, Treasury Wine Estates),
        // and so do funds of companies that mine gold.
        let type = inst.type.lowercased()
        if type.contains("stock") || type.contains("share") || type.contains("equity") || has(["miners", "mining", "mines"]) {
            return .only(.shares)
        }
        if has(["gold", "goud", "silver", "zilver", "precious metal", "precious metals", "physical metal", "physical metals",
                "platinum", "palladium"]) || starts(["commodit"]) {
            return .only(.gold)
        }
        if has(["money market", "overnight", "€str", "estr", "eonia", "t-bill", "t-bills", "treasury bill", "treasury bills", "cash"]) { return .only(.cash) }
        if has(["bond", "bonds", "treasury", "treasuries", "govt", "government", "aggregate", "fixed income", "obligaties", "obligations",
                "anleihen", "gilt", "gilts", "inflation linked", "inflation-linked", "corporate", "bund"]) || type.contains("bond") {
            return .only(.bonds)
        }
        return .only(.shares)
    }

    /// Sets one class and takes the difference from the others in proportion, so the split
    /// stays at 100% (typing 40 in Bonds of an all-shares fund gives 60/40).
    public mutating func set(_ c: AssetClass, to value: Double) {
        let v = max(0, min(100, value))
        let others = AssetClass.allCases.filter { $0 != c }
        let rest = 100 - v, sum = others.map { max(0, self[$0]) }.reduce(0, +)
        self[c] = v
        if sum > 0 {
            for o in others { self[o] = max(0, self[o]) / sum * rest }
        } else {
            for o in others { self[o] = 0 }
            self[c == .shares ? .bonds : .shares] = rest
        }
    }
}

/// What a data provider says a fund holds, kept with where and when it came from.
public struct FundAllocation: Codable, Hashable, Sendable {
    /// Shares, bonds and cash in percent of the fund (gold is not a class providers report).
    public var mix: AssetMix
    /// Percent the provider puts under "other" or "not classified": not in `mix`.
    public var other: Double
    public var source: String
    public var date: Date

    public init(mix: AssetMix, other: Double, source: String, date: Date) {
        self.mix = mix
        self.other = other
        self.source = source
        self.date = date
    }

    /// Usable as the split: most of the fund is in a known class.
    public var usable: Bool { mix.total > 0 && other < 50 }

    /// From a provider's classes and percentages ("Stock US": 98.7, "Bond": 0.3, "Cash": 1…).
    /// Short positions can make a part negative: it counts as 0. nil when nothing is known.
    public static func from(_ parts: [String: Double], source: String, date: Date) -> FundAllocation? {
        var m = AssetMix(), other = 0.0
        for (key, raw) in parts {
            let v = max(0, raw.isFinite ? raw : 0)
            let k = key.lowercased().replacingOccurrences(of: "_", with: " ")
            if k.hasPrefix("stock") || k.contains("equit") || k.contains("preferred") || k.contains("convert") { m.shares += v }
            else if k.contains("bond") || k.contains("fixed income") { m.bonds += v }
            else if k.contains("cash") || k.contains("money market") { m.cash += v }
            else { other += v }
        }
        guard m.total > 0 || other > 0 else { return nil }
        return FundAllocation(mix: m, other: other, source: source, date: date)
    }
}

/// The portfolio's split over the asset classes, in the base currency.
public struct AssetBreakdown: Hashable, Sendable {
    public var amounts: [AssetClass: Double]
    public var total: Double { amounts.values.reduce(0, +) }

    public init(amounts: [AssetClass: Double] = [:]) { self.amounts = amounts }

    public func amount(_ c: AssetClass) -> Double { amounts[c] ?? 0 }
    public func percent(_ c: AssetClass) -> Double { total > 0 ? amount(c) / total * 100 : 0 }

    public mutating func add(_ value: Double, mix: AssetMix) {
        for (c, f) in mix.fractions { amounts[c, default: 0] += value * f }
    }

    /// Shares and gold: the part whose value can swing a lot.
    public var growthPercent: Double { percent(.shares) + percent(.gold) }

    /// Cautious below 35% in shares and gold, Growth above 65%, Balanced in between.
    public var level: RiskLevel? {
        guard total > 0 else { return nil }
        return growthPercent < 35 ? .cautious : growthPercent > 65 ? .growth : .balanced
    }

    /// Holdings with their value in the base currency, the cash account (a negative balance
    /// counts as 0) and money held elsewhere with its class.
    public static func of(holdings: [(Instrument, Double)], cash: Double, elsewhere: [(AssetClass, Double)] = [],
                          mix: (Instrument) -> AssetMix) -> AssetBreakdown {
        var b = AssetBreakdown()
        for (inst, v) in holdings where v > 0 { b.add(v, mix: mix(inst)) }
        if cash > 0 { b.amounts[.cash, default: 0] += cash }
        for (c, v) in elsewhere where v > 0 { b.amounts[c, default: 0] += v }
        return b
    }
}

extension RiskLevel {
    /// What the level stands for, in terms of the asset split.
    public var band: String {
        switch self {
        case .cautious: "less than 35% in shares and gold"
        case .balanced: "35% to 65% in shares and gold"
        case .growth: "more than 65% in shares and gold"
        }
    }
}

/// A page where you can read what a fund holds and type the split yourself: justETF's profile
/// of the fund (by its ISIN), else a search there. Nothing is fetched: the page opens in your browser.
public enum FundPage {
    /// Funds and ETCs have such a page; a company's shares and cash don't.
    public static func applies(to inst: Instrument) -> Bool {
        let type = inst.type.lowercased()
        return !inst.isCash && !(type.contains("stock") || type.contains("common") || type == "share" || type == "shares")
    }

    public static func justETF(isin: String) -> URL {
        var c = URLComponents(string: "https://www.justetf.com/en/etf-profile.html")!
        c.queryItems = [URLQueryItem(name: "isin", value: isin.uppercased())]
        return c.url!
    }

    /// A search by the symbol's code (VWCE for VWCE.XETRA), or the name when there is no code.
    public static func justETFSearch(_ inst: Instrument) -> URL {
        let code = inst.symbol.split(separator: ".").first.map(String.init) ?? ""
        var c = URLComponents(string: "https://www.justetf.com/en/search.html")!
        c.queryItems = [URLQueryItem(name: "search", value: "ETFS"), URLQueryItem(name: "query", value: code.isEmpty ? inst.name : code)]
        return c.url!
    }
}
