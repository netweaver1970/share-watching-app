// SPDX-License-Identifier: Apache-2.0
// What the funds you hold are made of, from the holdings file each issuer publishes on the fund's
// page (iShares, Xtrackers, Amundi, Vanguard, SPDR…: a CSV, or an Excel file saved as CSV, or the
// table copied from the page). The columns are found by their names in English, Dutch, French
// or German. Put together with what you hold, that gives the companies, sectors, countries and
// currencies you own through all funds, and how much two funds overlap.
import Foundation

public struct FundHolding: Codable, Hashable, Sendable {
    public var name: String
    public var ticker: String?
    public var isin: String?
    public var sector: String?
    public var country: String?
    public var currency: String?
    /// Percent of the fund.
    public var weight: Double

    public init(name: String, ticker: String? = nil, isin: String? = nil, sector: String? = nil,
                country: String? = nil, currency: String? = nil, weight: Double) {
        self.name = name
        self.ticker = ticker
        self.isin = isin
        self.sector = sector
        self.country = country
        self.currency = currency
        self.weight = weight
    }
}

public struct FundHoldings: Codable, Hashable, Sendable {
    public var rows: [FundHolding]
    /// When it was read in.
    public var date: Date
    /// The file name, or "pasted".
    public var source: String

    public init(rows: [FundHolding], date: Date, source: String) {
        self.rows = rows
        self.date = date
        self.source = source
    }

    public var total: Double { rows.map(\.weight).reduce(0, +) }
}

public enum HoldingsImportError: LocalizedError, Equatable {
    case noTable
    public var errorDescription: String? {
        "No holdings table found: it needs a column with the holding's name and one with its weight (%)."
    }
}

public enum HoldingsImport {
    enum Column { case name, ticker, isin, sector, country, currency, weight }

    /// Which column a header names (lowercased), nil when none of ours.
    static func column(_ h: String) -> Column? {
        let h = h.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if h.isEmpty { return nil }
        if h.contains("isin") { return .isin }
        if ["weight", "gewicht", "poids", "gewichtung", "% of", "% net", "% du", "% van", "weighting", "% fund", "allocation"].contains(where: h.contains)
            || h == "%" { return .weight }
        if h.contains("ticker") || h == "symbol" || h == "code" || h.contains("bloomberg") { return .ticker }
        if h.contains("sector") || h.contains("secteur") || h.contains("sektor") || h.contains("industry") || h.contains("branche") { return .sector }
        if h.contains("location") || h.contains("country") || h == "land" || h.contains("pays") || h.contains("region") && !h.contains("sub") { return .country }
        if h.contains("currency") || h.contains("devise") || h.contains("valuta") || h.contains("währung") { return .currency }
        if h == "name" || h.contains("security") || h.contains("holding") || h.contains("constituent") || h == "naam" || h == "nom"
            || h.contains("description") || h.contains("bezeichnung") || h.contains("instrument") || h.contains("company") || h.contains("issuer") { return .name }
        return nil
    }

    /// A number as issuers write it: "1.234,56", "1,234.56", "0,47 %", "4.7".
    static func number(_ s: String) -> Double? {
        var t = s.replacingOccurrences(of: "%", with: "").replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: " ", with: "").trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { return nil }
        let comma = t.lastIndex(of: ","), dot = t.lastIndex(of: ".")
        if let c = comma, let d = dot {
            if c > d { t = t.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".") }
            else { t = t.replacingOccurrences(of: ",", with: "") }
        } else if comma != nil {
            t = t.replacingOccurrences(of: ",", with: ".")
        }
        return Double(t)
    }

    /// Splits a line on `sep`, minding quotes.
    static func fields(_ line: String, _ sep: Character) -> [String] {
        var out: [String] = [], cur = "", quoted = false
        var chars = Array(line)[...]
        while let c = chars.popFirst() {
            if c == "\"" {
                if quoted, chars.first == "\"" { cur.append("\""); chars.removeFirst() } else { quoted.toggle() }
            } else if c == sep && !quoted {
                out.append(cur); cur = ""
            } else {
                cur.append(c)
            }
        }
        out.append(cur)
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// The holdings in a file's text (CSV with , or ; or a tab-separated table copied from a page).
    public static func parse(_ text: String) throws -> [FundHolding] {
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        // The header: the first of the first 60 lines with a name and a weight column, for the
        // separator that finds one.
        for sep: Character in ["\t", ";", ","] {
            for (i, line) in lines.prefix(60).enumerated() where line.contains(sep) {
                let heads = fields(line, sep).map(column)
                guard let nameCol = heads.firstIndex(of: .name), let weightCol = heads.firstIndex(of: .weight) else { continue }
                func col(_ c: Column) -> Int? { heads.firstIndex(of: c) }
                var rows: [FundHolding] = []
                for l in lines[(i + 1)...] {
                    let f = fields(l, sep)
                    guard f.count > max(nameCol, weightCol) else { continue }
                    let name = f[nameCol]
                    guard !name.isEmpty, let w = number(f[weightCol]) else { continue }
                    func v(_ c: Column) -> String? { col(c).flatMap { f.indices.contains($0) ? f[$0] : nil }.flatMap { $0.isEmpty || $0 == "-" ? nil : $0 } }
                    rows.append(FundHolding(name: name, ticker: v(.ticker), isin: v(.isin), sector: v(.sector),
                                            country: v(.country), currency: v(.currency), weight: w))
                }
                guard !rows.isEmpty else { continue }
                // Weights given as fractions (0.0047): to percent.
                if rows.map(\.weight).reduce(0, +) <= 1.5 { rows = rows.map { var r = $0; r.weight *= 100; return r } }
                return rows
            }
        }
        throw HoldingsImportError.noTable
    }
}

public struct ExposureLine: Hashable, Sendable, Identifiable {
    public var name: String
    /// In the base currency.
    public var value: Double
    /// Of the funds that have holdings.
    public var percent: Double
    /// The funds it comes from (instrument ids).
    public var funds: [String]
    public var id: String { name }
}

public struct Overlap: Hashable, Sendable, Identifiable {
    public var a: String
    public var b: String
    /// The weight the two have in common, percent (0 none … 100 the same fund).
    public var percent: Double
    public var id: String { a + "|" + b }
}

public struct XRay: Sendable {
    public var companies: [ExposureLine]
    public var sectors: [ExposureLine]
    public var countries: [ExposureLine]
    public var currencies: [ExposureLine]
    public var overlaps: [Overlap]
    /// The value of the funds that have holdings, and of those that don't.
    public var covered: Double
    public var uncovered: Double

    /// The same company in different funds: by ISIN, else by its name without the legal form.
    public static func key(_ h: FundHolding) -> String {
        if let i = h.isin, ISIN.isValid(i) { return i.uppercased() }
        var n = " " + h.name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == " " } + " "
        for w in [" inc ", " corp ", " corporation ", " co ", " plc ", " ag ", " sa ", " nv ", " se ", " ltd ", " limited ",
                  " class a ", " class b ", " class c ", " cl a ", " a ", " the ", " holdings ", " group ", " reg ", " shs "] {
            n = n.replacingOccurrences(of: w, with: " ")
        }
        return n.split(separator: " ").joined(separator: " ")
    }

    /// - Parameter positions: what each fund is worth in the base currency, by instrument id.
    public static func of(positions: [String: Double], holdings: [String: FundHoldings]) -> XRay {
        let covered = positions.filter { holdings[$0.key] != nil && $0.value > 0 }
        let coveredValue = covered.values.reduce(0, +)
        let uncovered = positions.filter { holdings[$0.key] == nil && $0.value > 0 }.values.reduce(0, +)
        var companies: [String: (name: String, value: Double, funds: Set<String>)] = [:]
        var sectors: [String: (Double, Set<String>)] = [:], countries: [String: (Double, Set<String>)] = [:], currencies: [String: (Double, Set<String>)] = [:]
        for (id, value) in covered {
            guard let h = holdings[id], h.total > 0 else { continue }
            // Scaled to the file's own total (cash lines and rounding make it 98–102%).
            let scale = value / h.total
            for r in h.rows {
                let v = r.weight * scale
                let k = key(r)
                var c = companies[k] ?? (r.name, 0, [])
                c.value += v
                c.funds.insert(id)
                companies[k] = c
                func add(_ d: inout [String: (Double, Set<String>)], _ name: String?) {
                    let n = (name?.isEmpty == false ? name! : "Unknown")
                    var e = d[n] ?? (0, [])
                    e.0 += v
                    e.1.insert(id)
                    d[n] = e
                }
                add(&sectors, r.sector)
                add(&countries, r.country)
                add(&currencies, r.currency)
            }
        }
        func lines(_ d: [String: (Double, Set<String>)]) -> [ExposureLine] {
            d.map { ExposureLine(name: $0.key, value: $0.value.0, percent: coveredValue > 0 ? $0.value.0 / coveredValue * 100 : 0, funds: $0.value.1.sorted()) }
                .sorted { $0.value > $1.value }
        }
        let comp = companies.values.map { ExposureLine(name: $0.name, value: $0.value, percent: coveredValue > 0 ? $0.value / coveredValue * 100 : 0, funds: $0.funds.sorted()) }
            .sorted { $0.value > $1.value }
        // Overlap of each pair of funds: the weight they share.
        let ids = covered.keys.sorted()
        var overlaps: [Overlap] = []
        for (n, a) in ids.enumerated() {
            for b in ids.dropFirst(n + 1) {
                guard let ha = holdings[a], let hb = holdings[b] else { continue }
                overlaps.append(Overlap(a: a, b: b, percent: overlap(ha, hb)))
            }
        }
        return XRay(companies: comp, sectors: lines(sectors), countries: lines(countries), currencies: lines(currencies),
                    overlaps: overlaps.sorted { $0.percent > $1.percent }, covered: coveredValue, uncovered: uncovered)
    }

    /// Sum over the companies of the smaller of the two weights, each fund taken as 100%.
    public static func overlap(_ a: FundHoldings, _ b: FundHoldings) -> Double {
        func weights(_ h: FundHoldings) -> [String: Double] {
            let t = h.total
            guard t > 0 else { return [:] }
            return h.rows.reduce(into: [:]) { $0[key($1), default: 0] += $1.weight / t * 100 }
        }
        let wa = weights(a), wb = weights(b)
        return wa.reduce(0) { $0 + min($1.value, wb[$1.key] ?? 0) }
    }

    /// Where to find a fund's holdings file: its profile at justETF (which links to the issuer's
    /// page) and a search of the issuer's own site for the ISIN.
    public static func links(isin: String, name: String) -> [(title: String, url: URL)] {
        var out: [(String, URL)] = []
        if let u = URL(string: "https://www.justetf.com/en/etf-profile.html?isin=\(isin)") { out.append(("justETF profile", u)) }
        let issuers: [(String, String, String)] = [
            ("ishares", "iShares", "ishares.com"), ("xtrackers", "Xtrackers (DWS)", "etf.dws.com"), ("amundi", "Amundi", "amundietf.com"),
            ("lyxor", "Amundi", "amundietf.com"), ("vanguard", "Vanguard", "vanguard.co.uk"), ("spdr", "SPDR (State Street)", "ssga.com"),
            ("invesco", "Invesco", "invesco.com"), ("hsbc", "HSBC", "assetmanagement.hsbc.com"), ("ubs", "UBS", "ubs.com"),
            ("wisdomtree", "WisdomTree", "wisdomtree.eu"), ("vaneck", "VanEck", "vaneck.com"), ("franklin", "Franklin Templeton", "franklintempleton.com"),
            ("jpm", "J.P. Morgan", "am.jpmorgan.com"), ("j.p. morgan", "J.P. Morgan", "am.jpmorgan.com"), ("bnp", "BNP Paribas", "bnpparibas-am.com"),
            ("l&g", "L&G", "lgim.com"), ("legal & general", "L&G", "lgim.com"), ("fidelity", "Fidelity", "fidelity.co.uk"),
        ]
        let n = name.lowercased()
        var q = URLComponents(string: "https://duckduckgo.com/")!
        if let i = issuers.first(where: { n.contains($0.0) }) {
            q.queryItems = [URLQueryItem(name: "q", value: "\(isin) holdings site:\(i.2)")]
            if let u = q.url { out.append(("\(i.1) fund page (search)", u)) }
        } else {
            q.queryItems = [URLQueryItem(name: "q", value: "\(isin) ETF holdings")]
            if let u = q.url { out.append(("Issuer page (search)", u)) }
        }
        return out
    }
}
