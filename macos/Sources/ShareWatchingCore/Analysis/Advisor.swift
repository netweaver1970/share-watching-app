// SPDX-License-Identifier: Apache-2.0
// The advisor: next steps (buy, sell, hold, review) from the portfolio, the target mix, the plan,
// the tax allowance and the investor's own preferences. Rule-based checks always run; a language
// model can be asked for a second opinion on the same facts. Suggestions only: the investor
// decides and places the orders.
import Foundation

public enum RiskLevel: String, Codable, CaseIterable, Identifiable, Sendable {
    case cautious = "Cautious", balanced = "Balanced", growth = "Growth"
    public var id: String { rawValue }
}

/// What the investor wants: used by the rules and given to the language model.
public struct InvestorProfile: Codable, Hashable, Sendable {
    public var risk: RiskLevel = .balanced
    /// Years until the money is needed.
    public var horizonYears = 10
    /// Cash ready to invest now, in the base currency.
    public var cashToInvest: Double = 0
    /// Largest share of the portfolio one holding should be (percent).
    public var maxPosition: Double = 60
    /// How far a weight may drift from its target before it is flagged (percentage points).
    public var driftBand: Double = 5
    /// Rebalance by directing new money rather than selling (selling costs tax and fees).
    public var avoidSelling = true
    /// Suggest selling and buying back to use the yearly tax-free allowance.
    public var useTaxAllowance = true
    /// Anything else, in the investor's own words (sectors to avoid, ethical wishes, goals).
    public var notes = ""

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        risk = (try? c.decodeIfPresent(RiskLevel.self, forKey: .risk)) ?? .balanced
        horizonYears = try c.decodeIfPresent(Int.self, forKey: .horizonYears) ?? 10
        cashToInvest = try c.decodeIfPresent(Double.self, forKey: .cashToInvest) ?? 0
        maxPosition = try c.decodeIfPresent(Double.self, forKey: .maxPosition) ?? 60
        driftBand = try c.decodeIfPresent(Double.self, forKey: .driftBand) ?? 5
        avoidSelling = try c.decodeIfPresent(Bool.self, forKey: .avoidSelling) ?? true
        useTaxAllowance = try c.decodeIfPresent(Bool.self, forKey: .useTaxAllowance) ?? true
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
    }
}

/// One holding (or a target without a holding yet), all money in the base currency.
public struct AdvisorHolding: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var symbol: String
    public var name: String
    public var currency: String
    public var units: Double
    public var value: Double
    public var costBasis: Double
    /// Target weight in percent (0 = no target).
    public var target: Double
    /// Latest price in the listing's own currency.
    public var price: Double?
    /// The same price in the base currency.
    public var basePrice: Double?
    public var fromHigh52: Double?
    public var fromSMA200: Double?
    /// Units that can be sold with the taxable gain inside this year's allowance.
    public var taxFreeUnits: Double?
    /// Taxable gain if all units were sold now (base currency).
    public var unrealisedTaxGain: Double?

    public init(id: String, symbol: String, name: String = "", currency: String = "", units: Double = 0, value: Double = 0,
                costBasis: Double = 0, target: Double = 0, price: Double? = nil, basePrice: Double? = nil, fromHigh52: Double? = nil,
                fromSMA200: Double? = nil, taxFreeUnits: Double? = nil, unrealisedTaxGain: Double? = nil) {
        self.id = id
        self.symbol = symbol
        self.name = name
        self.currency = currency
        self.units = units
        self.value = value
        self.costBasis = costBasis
        self.target = target
        self.price = price
        self.basePrice = basePrice
        self.fromHigh52 = fromHigh52
        self.fromSMA200 = fromSMA200
        self.taxFreeUnits = taxFreeUnits
        self.unrealisedTaxGain = unrealisedTaxGain
    }
}

/// The facts the advice is based on.
/// A group of the target allocation, for the advisor: shares are of everything, cash and money held elsewhere included.
public struct AdvisorGroup: Codable, Hashable, Sendable {
    public var name: String
    public var value: Double
    public var weight: Double
    public var target: Double
    /// AdvisorHolding ids of its ETFs.
    public var members: [String]
    /// It has ETFs to buy.
    public var buyable: Bool
    /// Holdings (or the cash) that are in no group.
    public var ungrouped: Bool
    public init(name: String, value: Double, weight: Double, target: Double, members: [String], buyable: Bool, ungrouped: Bool = false) {
        self.ungrouped = ungrouped
        self.name = name
        self.value = value
        self.weight = weight
        self.target = target
        self.members = members
        self.buyable = buyable
    }
}

public struct AdvisorSnapshot: Codable, Hashable, Sendable {
    public var date: Date
    public var baseCurrency: String
    public var holdings: [AdvisorHolding]
    /// Other instruments on the watchlists (symbol and name), as candidates.
    public var watchlist: [String]
    public var minOrder: Double
    public var broker: String
    public var planMonthly: Double?
    public var planDue: Bool
    public var planMissedMonths: Int
    public var taxYear: Int
    public var taxRate: Double
    /// Tax-free allowance left this year (euro), nil when tax rules don't apply yet.
    public var taxHeadroom: Double?
    /// Cash on the account (base currency), when the portfolio keeps one.
    public var cashBalance: Double?
    /// The target allocation's groups, when they hold the target mix (then they, not the holdings' targets, decide).
    public var groups: [AdvisorGroup]?
    /// What the cash to invest buys, by holding id, worked out over the groups (with `groups`).
    public var groupBuys: [String: Double]?
    /// Percent of everything (cash and money held elsewhere included) in shares, bonds, gold and cash.
    public var assetSplit: [String: Double]?
    /// The risk level that split amounts to (see `AssetBreakdown.level`).
    public var portfolioRisk: RiskLevel?

    public init(date: Date = .now, baseCurrency: String = "EUR", holdings: [AdvisorHolding], watchlist: [String] = [],
                minOrder: Double = 250, broker: String = "", planMonthly: Double? = nil, planDue: Bool = false,
                planMissedMonths: Int = 0, taxYear: Int, taxRate: Double = 0.1, taxHeadroom: Double? = nil,
                cashBalance: Double? = nil) {
        self.cashBalance = cashBalance
        self.date = date
        self.baseCurrency = baseCurrency
        self.holdings = holdings
        self.watchlist = watchlist
        self.minOrder = minOrder
        self.broker = broker
        self.planMonthly = planMonthly
        self.planDue = planDue
        self.planMissedMonths = planMissedMonths
        self.taxYear = taxYear
        self.taxRate = taxRate
        self.taxHeadroom = taxHeadroom
    }

    public var totalValue: Double { holdings.map(\.value).reduce(0, +) }
    public var hasTargets: Bool { groups?.contains { $0.target > 0 } ?? holdings.contains { $0.target > 0 } }
    public func weight(_ h: AdvisorHolding) -> Double { totalValue > 0 ? h.value / totalValue * 100 : 0 }
    /// Targets scaled to add up to 100.
    public func scaledTarget(_ h: AdvisorHolding) -> Double {
        let sum = holdings.map(\.target).reduce(0, +)
        return sum > 0 ? h.target / sum * 100 : 0
    }
}

public struct AdvisorSuggestion: Codable, Hashable, Sendable, Identifiable {
    public enum Action: String, Codable, Sendable, CaseIterable {
        case buy = "Buy", sell = "Sell", hold = "Hold", review = "Review", info = "Note"
    }
    public var id = UUID()
    public var action: Action
    public var symbol: String?
    /// Amount in the base currency.
    public var amount: Double?
    public var units: Double?
    public var title: String
    public var reason: String
    /// Lower comes first.
    public var priority: Int

    public init(action: Action, symbol: String? = nil, amount: Double? = nil, units: Double? = nil,
                title: String, reason: String, priority: Int = 5) {
        self.action = action
        self.symbol = symbol
        self.amount = amount
        self.units = units
        self.title = title
        self.reason = reason
        self.priority = priority
    }
}

public enum AdvisorRules {
    static func money(_ v: Double, _ ccy: String) -> String {
        Currencies.symbol(ccy) + " " + v.formatted(.number.precision(.fractionLength(0)))
    }

    static func pct(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) + "%" }

    public static func suggestions(_ s: AdvisorSnapshot, profile p: InvestorProfile, calendar: Calendar = .utcGregorian) -> [AdvisorSuggestion] {
        var out: [AdvisorSuggestion] = []
        let ccy = s.baseCurrency
        let total = s.totalValue

        if !s.hasTargets {
            out.append(.init(action: .info, title: "Set a target mix",
                             reason: "Without target weights (groups with a target share on Portfolio → Allocation, or per ETF under Rebalance) the advisor can't tell what is under- or overweight. A target mix is also what the monthly plan buys towards.",
                             priority: 0))
        }
        if s.planDue {
            out.append(.init(action: .review, title: "This month's plan is due",
                             reason: "Open Monthly plan to see the orders, place them at \(s.broker.isEmpty ? "your broker" : s.broker) and mark the month done.",
                             priority: 1))
        }
        if s.planMissedMonths > 0 {
            out.append(.init(action: .review, title: "\(s.planMissedMonths) plan month\(s.planMissedMonths == 1 ? "" : "s") not done",
                             reason: "Months with nothing logged. If you did invest, mark them done so the carry-over is right; if not, the cash may still be waiting to be invested.",
                             priority: 3))
        }

        if let c = s.cashBalance, c >= max(1, s.minOrder), p.cashToInvest <= 0 {
            out.append(.init(action: .review, amount: c, title: "\(money(c, ccy)) cash on the account",
                             reason: "Uninvested cash. Enter what you want to invest as cash to invest now (keep a buffer for costs and emergencies) to see where it would go.",
                             priority: 3))
        }

        // New cash: buy towards the target mix, the most underweight first. With groups, the
        // groups' plan decides (the same as the Rebalance page and the monthly plan).
        if p.cashToInvest >= max(1, s.minOrder), s.hasTargets, let groups = s.groups {
            for h in s.holdings {
                guard let buy = s.groupBuys?[h.id], buy > 0.005 else { continue }
                let g = groups.first { $0.members.contains(h.id) }
                let units = h.basePrice.flatMap { $0 > 0 ? (buy / $0).rounded(.down) : nil }
                out.append(.init(action: .buy, symbol: h.symbol, amount: buy, units: units,
                                 title: "Buy \(money(buy, ccy)) of \(h.symbol)",
                                 reason: g.map { "For \($0.name): \(pct($0.weight)) of everything now against a target of \(pct($0.target)). New money goes to the groups furthest below target first, then within a group to its ETFs." }
                                     ?? "Towards your groups' targets.",
                                 priority: 2))
            }
        } else if p.cashToInvest >= max(1, s.minOrder), s.hasTargets {
            let lines = Rebalancer.plan(s.holdings.map { RebalanceHolding(id: $0.id, value: $0.value, target: $0.target) },
                                        cash: p.cashToInvest, minOrder: s.minOrder)
            for l in lines where l.buy > 0 {
                guard let h = s.holdings.first(where: { $0.id == l.id }) else { continue }
                let units = h.basePrice.flatMap { $0 > 0 ? (l.buy / $0).rounded(.down) : nil }
                out.append(.init(action: .buy, symbol: h.symbol, amount: l.buy, units: units,
                                 title: "Buy \(money(l.buy, ccy)) of \(h.symbol)",
                                 reason: "\(pct(l.weight)) now against a target of \(pct(l.target)); this brings it to \(pct(l.weightAfter)). Furthest below target gets the new money first.",
                                 priority: 2))
            }
        }

        // Drift without new cash: per group when the groups hold the target mix.
        if let groups = s.groups, s.hasTargets {
            for g in groups where g.target > 0 || g.value > 0 {
                let d = g.weight - g.target
                guard abs(d) > p.driftBand else { continue }
                let gap = abs(d) / 100 * groups.map(\.value).reduce(0, +)
                if g.ungrouped {
                    out.append(.init(action: .review, amount: g.value,
                                     title: "\(g.name): \(pct(g.weight)) of everything",
                                     reason: "This counts towards no target. Put it in a group on Portfolio → Allocation (or make a group for it), so the mix accounts for it.",
                                     priority: 4))
                } else if d < 0 {
                    out.append(.init(action: .buy, amount: gap,
                                     title: "\(g.name) is \(pct(-d)) under target",
                                     reason: "\(pct(g.weight)) of everything against \(pct(g.target)). "
                                         + (g.buyable ? "Point the next buys at it; about \(money(gap, ccy)) would close the gap."
                                                      : "It has no ETF to buy: add one to the group, or top it up outside the app."),
                                     priority: 3))
                } else if !g.buyable {
                    out.append(.init(action: .review, amount: gap,
                                     title: "\(g.name) is \(pct(d)) over target",
                                     reason: "\(pct(g.weight)) of everything against \(pct(g.target)). Investing about \(money(gap, ccy)) of it in the groups below target restores the mix.",
                                     priority: 4))
                } else if p.avoidSelling {
                    out.append(.init(action: .hold,
                                     title: "Pause buying \(g.name) (\(pct(d)) over target)",
                                     reason: "\(pct(g.weight)) of everything against \(pct(g.target)). New money to the other groups brings it back without selling, so no tax or extra fees.",
                                     priority: 4))
                } else {
                    out.append(.init(action: .sell, amount: gap, title: "Trim \(g.name)",
                                     reason: "\(pct(g.weight)) of everything against \(pct(g.target)). Selling about \(money(gap, ccy)) restores the mix; count the stock exchange tax, fees and possibly capital gains tax.",
                                     priority: 4))
                }
            }
        } else if s.hasTargets, total > 0 {
            for h in s.holdings where h.target > 0 || h.value > 0 {
                let w = s.weight(h), t = s.scaledTarget(h), d = w - t
                guard abs(d) > p.driftBand else { continue }
                if d < 0 {
                    out.append(.init(action: .buy, symbol: h.symbol, amount: -d / 100 * total,
                                     title: "\(h.symbol) is \(pct(-d)) under target",
                                     reason: "\(pct(w)) of the portfolio against \(pct(t)). Point the next buys at it; about \(money(-d / 100 * total, ccy)) would close the gap.",
                                     priority: 3))
                } else if p.avoidSelling {
                    out.append(.init(action: .hold, symbol: h.symbol,
                                     title: "Pause buying \(h.symbol) (\(pct(d)) over target)",
                                     reason: "\(pct(w)) against \(pct(t)). New money to the others brings it back without selling, so no tax or extra fees.",
                                     priority: 4))
                } else {
                    let amount = d / 100 * total
                    var why = "\(pct(w)) against \(pct(t)). Selling about \(money(amount, ccy)) restores the mix."
                    if let free = h.taxFreeUnits, let pr = h.basePrice, free * pr >= amount {
                        why += " That fits in this year's tax-free allowance."
                    } else if (h.unrealisedTaxGain ?? 0) > 0 {
                        why += " Part of the gain may be taxed at \(pct(s.taxRate * 100)); count the stock exchange tax and fees too."
                    }
                    out.append(.init(action: .sell, symbol: h.symbol, amount: amount, title: "Trim \(h.symbol)", reason: why, priority: 4))
                }
            }
        }

        // Concentration.
        for h in s.holdings where total > 0 && s.weight(h) > p.maxPosition {
            out.append(.init(action: .review, symbol: h.symbol,
                             title: "\(h.symbol) is \(pct(s.weight(h))) of the portfolio",
                             reason: "More than the \(pct(p.maxPosition)) you set as the largest share for one holding. Fine for a broad index fund; worth a look for a single stock or sector.",
                             priority: 4))
        }

        // The tax-free allowance: realise gains up to it, buy back, and the cost basis steps up.
        if p.useTaxAllowance, let room = s.taxHeadroom, room > 0 {
            let month = calendar.component(.month, from: s.date)
            let candidates = s.holdings.filter { ($0.unrealisedTaxGain ?? 0) > 0 && ($0.taxFreeUnits ?? 0) > 0 }
                .sorted { ($0.unrealisedTaxGain ?? 0) > ($1.unrealisedTaxGain ?? 0) }
            if let h = candidates.first {
                let used = min(room, h.unrealisedTaxGain ?? 0)
                if used >= 500 || month >= 11 {
                    let units = h.taxFreeUnits ?? 0
                    out.append(.init(action: .review, symbol: h.symbol, units: units,
                                     title: "Use the tax-free allowance with \(h.symbol)",
                                     reason: "\(money(room, "EUR")) of this year's allowance is left. Selling \(units.formatted()) units and buying them back realises about \(money(used, "EUR")) of gain tax-free and raises your cost basis, so less is taxed later. It costs the stock exchange tax and fees twice and a day or two out of the market. \(month >= 10 ? "The year ends soon: unused allowance only partly carries forward." : "There is time: this can wait until the last months of the year.")",
                                     priority: month >= 10 ? 2 : 6))
                }
            }
        }

        // Falls, against the horizon.
        for h in s.holdings where h.value > 0 {
            guard let fall = h.fromHigh52, fall <= -20 else { continue }
            if p.horizonYears >= 5 {
                out.append(.init(action: .hold, symbol: h.symbol, title: "\(h.symbol) is \(pct(-fall)) below its 52-week high",
                                 reason: "With \(p.horizonYears) years to go, selling after a fall locks in the loss; for a broad index, buying on plan usually does better than waiting.",
                                 priority: 5))
            } else {
                out.append(.init(action: .review, symbol: h.symbol, title: "\(h.symbol) is \(pct(-fall)) below its 52-week high",
                                 reason: "You need the money within \(p.horizonYears) year\(p.horizonYears == 1 ? "" : "s"). Check that a further fall wouldn't hurt your plans.",
                                 priority: 3))
            }
        }

        if let r = s.portfolioRisk, r != p.risk, let split = s.assetSplit {
            let growth = (split[AssetClass.shares.rawValue] ?? 0) + (split[AssetClass.gold.rawValue] ?? 0)
            let more = RiskLevel.allCases.firstIndex(of: r)! > RiskLevel.allCases.firstIndex(of: p.risk)!
            out.append(.init(action: .review, title: "Your mix is \(r.rawValue), your profile \(p.risk.rawValue)",
                             reason: "\(pct(growth)) of everything is in shares and gold (\(p.risk.rawValue) is \(p.risk.band)). "
                                + (more ? "It can fall further than you said suits you: direct new money to bonds or cash, or change your profile."
                                        : "It takes less risk than you said suits you: direct new money to shares, or change your profile."),
                             priority: 4))
        }

        if p.horizonYears < 3 && total > 0 && p.risk != .growth {
            out.append(.init(action: .review, title: "Short horizon",
                             reason: "Money needed within \(p.horizonYears) year\(p.horizonYears == 1 ? "" : "s") is usually kept out of shares: they can fall 30% or more and take years to recover.",
                             priority: 2))
        }

        if out.isEmpty {
            out.append(.init(action: .hold, title: "Nothing to do",
                             reason: "The mix is within \(pct(p.driftBand)) of target and nothing else needs attention. Keep to the plan.",
                             priority: 9))
        }
        return out.sorted { $0.priority < $1.priority }
    }
}

// MARK: - The language-model prompt and its reply

public struct AdvisorReply: Sendable, Hashable {
    public var summary: String
    public var suggestions: [AdvisorSuggestion]
    public var cautions: [String]
}

public enum AdvisorPrompt {
    public static let system = """
    You help a private, long-term investor decide their next steps. You get their portfolio, target mix, \
    monthly plan, tax situation and preferences as JSON, plus the checks the app's own rules already made.

    Work only from the data given; don't invent prices, news or figures. Amounts are in the base currency \
    given. Respect the investor's preferences and horizon. Prefer low-cost, diversified choices and doing \
    little: trading costs fees, a stock exchange tax and possibly capital gains tax. Only suggest an \
    instrument that is in the holdings or on the watchlist; say so in a caution if something else would fit \
    better. When the rules already cover a point, agree, refine or disagree with reasons rather than repeat it.

    Reply with JSON only, no other text, in this shape:
    {"summary": "two or three sentences",
     "actions": [{"action": "buy|sell|hold|review", "symbol": "SYMBOL or null", "amount": number or null,
                  "units": number or null, "title": "short imperative", "reason": "why, in one or two sentences"}],
     "cautions": ["risks or things to check"]}
    When the snapshot has "groups", they hold the target mix: judge under- and overweight per group (shares of everything, cash and money held elsewhere included), not per holding; "groupBuys" is where the cash to invest would go.
    "assetSplit" is the share of everything in shares, bonds, gold and cash, and "portfolioRisk" the risk level it amounts to; compare it with the investor's own risk level.
    Keep it to at most 6 actions, most important first. These are suggestions; the investor decides.
    """

    public static func user(_ s: AdvisorSnapshot, profile: InvestorProfile, rules: [AdvisorSuggestion]) -> String {
        struct Payload: Encodable {
            var snapshot: AdvisorSnapshot
            var profile: InvestorProfile
            var ruleChecks: [Check]
        }
        struct Check: Encodable { var action: String; var symbol: String?; var title: String; var reason: String }
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        let body = Payload(snapshot: s, profile: profile,
                           ruleChecks: rules.map { Check(action: $0.action.rawValue, symbol: $0.symbol, title: $0.title, reason: $0.reason) })
        let json = (try? e.encode(body)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
        return "Here is my situation. What should my next steps be?\n\n" + json
    }

    /// Reads the model's JSON, tolerating text or code fences around it.
    public static func parse(_ text: String) -> AdvisorReply? {
        guard let a = text.firstIndex(of: "{"), let b = text.lastIndex(of: "}"), a < b,
              let obj = try? JSONSerialization.jsonObject(with: Data(text[a...b].utf8)) as? [String: Any] else { return nil }
        func num(_ v: Any?) -> Double? {
            if let d = v as? Double { return d }
            if let i = v as? Int { return Double(i) }
            if let s = v as? String { return Double(s) }
            return nil
        }
        let actions = (obj["actions"] as? [[String: Any]] ?? []).enumerated().map { i, a -> AdvisorSuggestion in
            let raw = (a["action"] as? String ?? "review").lowercased()
            let action: AdvisorSuggestion.Action = switch raw {
            case "buy": .buy
            case "sell": .sell
            case "hold": .hold
            case "note", "info": .info
            default: .review
            }
            let sym = (a["symbol"] as? String).flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }
            return AdvisorSuggestion(action: action, symbol: sym, amount: num(a["amount"]), units: num(a["units"]),
                                     title: a["title"] as? String ?? (sym.map { "\(action.rawValue) \($0)" } ?? action.rawValue),
                                     reason: a["reason"] as? String ?? "", priority: i)
        }
        return AdvisorReply(summary: obj["summary"] as? String ?? "", suggestions: actions,
                            cautions: obj["cautions"] as? [String] ?? [])
    }
}
