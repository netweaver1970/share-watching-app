// SPDX-License-Identifier: Apache-2.0
// What to look at before an order: whether the markets that price the fund are open, the
// spread, the costs as a share of the order, and where the price stands against its 52-week
// range and 200-day average. It describes when and at what price you would trade, not whether
// the fund is good value: no verdict, no advice.
import Foundation

public struct EntryCheck: Hashable, Sendable {
    public enum Tone: Hashable, Sendable { case good, neutral, caution }

    public struct Line: Hashable, Sendable {
        public var tone: Tone
        public var title: String
        public var detail: String
        public init(_ tone: Tone, _ title: String, _ detail: String) {
            self.tone = tone
            self.title = title
            self.detail = detail
        }
    }

    public var lines: [Line]

    /// Minutes after the opening and before the close when spreads are usually widest.
    public static let edgeMinutes = 15.0

    /// - Parameters:
    ///   - price: the latest price (else the last close of `bars`).
    ///   - bars: daily bars, oldest first (a year or more gives the 52-week range and the 200-day average).
    ///   - spreadPercent: the assumed full bid–ask spread from the instrument's cost settings.
    ///   - feesPercent: commission, tax and currency fee as a percent of the order (nil without a quantity).
    public static func make(_ inst: Instrument, price: Double?, previousClose: Double?, bars: [Bar], now: Date,
                            spreadPercent: Double, feesPercent: Double?, liveSpread: Double? = nil) -> EntryCheck {
        var lines = [timing(inst, now: now)]
        lines.append(liveSpread.map(spreadNow) ?? spread(spreadPercent))
        if let f = feesPercent { lines.append(fees(f)) }
        let p = price ?? bars.last?.close
        if let p, p > 0 {
            if let l = range(p, bars: bars, now: now, currency: inst.currency) { lines.append(l) }
            lines.append(average(p, bars: bars, currency: inst.currency))
            if let pc = previousClose, pc > 0 {
                let move = (p / pc - 1) * 100
                if abs(move) >= 2 {
                    lines.append(Line(.neutral, "Moved \(signed(move)) today",
                                      "A market order takes the price at that moment; a limit order sets the most you pay (or the least you get)."))
                }
            }
        }
        return EntryCheck(lines: lines)
    }

    // MARK: lines

    /// Whether the fund is priced while its main market is open.
    static func timing(_ inst: Instrument, now: Date) -> Line {
        let usListing = inst.symbol.uppercased().hasSuffix(".US") || inst.exchange.uppercased() == "US"
        let st = TradingWindow.status(at: now)
        let t = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
        let next = st.nextOverlap.map { " The next time Europe and New York are both open: \($0.formatted(.dateTime.weekday(.abbreviated))) \(t($0))." } ?? ""
        if usListing {
            let usOpen = st.phase == .us || st.phase == .overlap
            return usOpen ? Line(.good, "New York is open", "The listing's own market is trading.")
                          : Line(.caution, "New York is closed",
                                 "An order waits for the next opening, when prices and spreads are the least settled: a limit order protects you.")
        }
        switch st.phase {
        case .closed, .us:
            return Line(.caution, "European exchanges are closed",
                        "An order waits for the next opening, when spreads are widest: a limit order protects you." + next)
        case .europe, .overlap:
            if let s = europeSession(now) {
                if now < s.start.addingTimeInterval(edgeMinutes * 60) {
                    return Line(.caution, "Just after the opening", "Spreads are usually widest in the first \(Int(edgeMinutes)) minutes; they narrow after \(t(s.start.addingTimeInterval(edgeMinutes * 60))).")
                }
                if now > s.end.addingTimeInterval(-edgeMinutes * 60) {
                    return Line(.caution, "Just before the close", "Spreads usually widen in the last \(Int(edgeMinutes)) minutes before \(t(s.end)).")
                }
            }
            if st.phase == .overlap {
                return Line(.good, "Europe and New York are both open", "Spreads are usually tightest now, also for funds with US or world shares.")
            }
            if holdsUS(inst) {
                return Line(.neutral, "Only Europe is open",
                            "A fund with US or world shares is priced without New York until it opens, so spreads are usually wider." + next)
            }
            return Line(.good, "European exchanges are open", "The market of a European fund's shares is trading.")
        }
    }

    static func spread(_ pct: Double) -> Line {
        let tone: Tone = pct <= 0.15 ? .good : pct <= 0.5 ? .neutral : .caution
        return Line(tone, "Spread about \(plain(pct))% (assumed)",
                    "From the instrument's cost settings; half of it is paid on each order. The data feed has no live bid and ask: check them on the broker's order screen. Large ETFs are usually under 0.1%.")
    }

    /// The spread from the latest bid and ask (a source that gives them, such as Saxo).
    static func spreadNow(_ pct: Double) -> Line {
        let tone: Tone = pct <= 0.15 ? .good : pct <= 0.5 ? .neutral : .caution
        return Line(tone, "Spread \(plain(pct))% now",
                    "From the latest bid and ask (they may be delayed); half of it is paid on each order. Large ETFs are usually under 0.1%.")
    }

    static func fees(_ pct: Double) -> Line {
        if pct >= 1 {
            return Line(.caution, "Fees are \(plain(pct))% of this order",
                        "Commission, stock exchange tax and currency fee. A larger, less frequent order costs relatively less.")
        }
        return Line(pct >= 0.5 ? .neutral : .good, "Fees are \(plain(pct))% of this order", "Commission, stock exchange tax and currency fee.")
    }

    /// Where the price stands in the range of the last 52 weeks (or the history there is).
    static func range(_ p: Double, bars: [Bar], now: Date, currency: String) -> Line? {
        let year = bars.filter { $0.time >= now.addingTimeInterval(-365 * 86_400) && $0.high > 0 && $0.low > 0 }
        guard year.count >= 20, let first = year.first?.time else { return nil }
        let hi = max(year.map(\.high).max()!, p), lo = min(year.map(\.low).min()!, p)
        let months = Int((now.timeIntervalSince(first) / (30.4 * 86_400)).rounded())
        let span = months >= 11 ? "52-week" : "\(months)-month"
        let below = (1 - p / hi) * 100
        let where_ = hi > lo ? Int(((p - lo) / (hi - lo) * 100).rounded()) : 100
        let title = below < 1 ? "At its \(span) high" : "\(plain(below))% below its \(span) high"
        return Line(.neutral, title,
                    "Range \(money(lo)) – \(money(hi)) \(currency), now \(where_)% of the way up. A fall makes each unit cheaper, but says nothing about whether it has stopped falling.")
    }

    /// The price against its average close of the last 200 trading days.
    static func average(_ p: Double, bars: [Bar], currency: String) -> Line {
        let closes = bars.map(\.close).filter { $0 > 0 }
        if closes.isEmpty {
            return Line(.neutral, "No price history", "The data provider gave no daily prices for it.")
        }
        guard closes.count >= 200 else {
            return Line(.neutral, "No 200-day average yet", "\(closes.count) days of history; 200 are needed.")
        }
        let ma = closes.suffix(200).reduce(0, +) / 200
        let d = (p / ma - 1) * 100
        let title = abs(d) < 0.5 ? "At its 200-day average" : "\(plain(abs(d)))% \(d > 0 ? "above" : "below") its 200-day average"
        return Line(.neutral, title, "Average \(money(ma)) \(currency). It shows the trend, not the value: prices can stay above or below it for a long time.")
    }

    /// How far the price is below its highest close in the history, next to the declines before.
    public static func decline(_ p: Double, bars: [Bar], currency: String) -> Line? {
        let b = bars.filter { $0.close > 0 }
        guard b.count >= 60, let top = b.max(by: { $0.close < $1.close }) else { return nil }
        let below = (1 - p / max(top.close, p)) * 100
        let past = ContextAnalysis.drawdowns(b, threshold: 10).filter { $0.recoveryDate != nil }
        let y = (b.last!.time.timeIntervalSince(b.first!.time) / (365.25 * 86_400)).rounded()
        let years = y <= 1 ? "first year of prices" : "\(Int(y)) years of history"

        let history = past.isEmpty ? "No recovered decline of 10% or more in its \(years)."
            : "In its \(years): \(past.count) recovered decline\(past.count == 1 ? "" : "s") of 10% or more, the deepest \(plain(abs(past.map(\.depth).min()!)))%."
        if below < 1 {
            return Line(.neutral, "At its highest close", history)
        }
        return Line(.neutral, "\(plain(below))% below its highest close",
                    "Highest close \(money(top.close)) \(currency) on \(top.time.formatted(date: .abbreviated, time: .omitted)). " + history)
    }

    /// What the order does to the mix: the fund's share of what you hold before and after, next to its target.
    /// - Parameters:
    ///   - values: what each holding is worth now (base currency), by id.
    ///   - amount: the order in the base currency (negative for a sale).
    ///   - target: the fund's target share in percent, if one is set.
    public static func allocation(id: String, symbol: String, values: [String: Double], amount: Double, target: Double?) -> Line? {
        let total = values.values.reduce(0, +)
        let before = values[id] ?? 0
        let after = max(0, before + amount)
        let totalAfter = max(0, total + amount)
        guard totalAfter > 0, amount != 0 else { return nil }
        let wb = total > 0 ? before / total * 100 : 0, wa = after / totalAfter * 100
        var detail = "\(symbol) would be \(plain(wa))% of your holdings, from \(plain(wb))%."
        var tone = Tone.neutral
        if let t = target {
            let gapBefore = abs(wb - t), gapAfter = abs(wa - t)
            detail += " Target \(plain(t))%: "
            if gapAfter + 0.5 < gapBefore { detail += "closer to it."; tone = .good }
            else if gapAfter > gapBefore + 0.5 { detail += "further from it."; tone = gapAfter > 5 ? .caution : .neutral }
            else { detail += "about as close as before." }
        } else {
            detail += " It has no target in your mix (Rebalance)."
        }
        return Line(tone, "Your mix: \(plain(wb))% → \(plain(wa))%", detail)
    }

    // MARK: helpers

    /// A fund with US or world shares, from its name: priced best while New York is open.
    public static func holdsUS(_ inst: Instrument) -> Bool {
        let text = " " + inst.name.lowercased().replacingOccurrences(of: #"[^\p{L}\p{N}&]+"#, with: " ", options: .regularExpression) + " "
        let words = ["s&p", "s&p500", "sp500", "sp 500", "nasdaq", "world", "all world", "acwi", "usa", "us", "u s", "america",
                     "american", "russell", "dow jones", "global"]
        return words.contains { text.contains(" " + $0 + " ") }
    }

    static func europeSession(_ now: Date) -> DateInterval? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: MarketHours.europe.timeZone)!
        let d = cal.dateComponents([.year, .month, .day], from: now)
        return MarketHours.europe.session(year: d.year!, month: d.month!, day: d.day!)
    }

    static func plain(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(v < 10 ? 1 : 0))) }
    static func signed(_ v: Double) -> String { (v > 0 ? "+" : "") + plain(v) + "%" }
    static func money(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(2))) }
}
