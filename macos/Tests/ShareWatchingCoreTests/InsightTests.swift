// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct BuyingRhythmTests {
    let xetra = Instrument(symbol: "XDEW.XETRA", currency: "EUR", providerID: "p")
    let brussels = Instrument(symbol: "VWCE.BR", currency: "EUR", providerID: "p")
    func info(_ i: Instrument) -> InstrumentCostInfo { InstrumentCostInfo(tob: .eea, tobVerified: true, spreadPercent: 0.1) }

    @Test func fixedFeesWeighLessWhenBuyingLessOften() {
        // Re=Bel on Xetra: €15 per order. €200 a month into one fund.
        let o = BuyingRhythm.options(monthly: 200, funds: [(xetra, 1)], tariff: .rebel, info: info)
        let monthly = o.first { $0.months == 1 }!, yearly = o.first { $0.months == 12 }!
        #expect(monthly.ordersPerYear == 12)
        #expect(abs(monthly.costPerYear - 12 * (15 + 200 * 0.0012 + 200 * 0.0005)) < 0.01)
        #expect(yearly.costPercent < monthly.costPercent)
        #expect(yearly.averageWait == 5.5)
        #expect(o.allSatisfy { $0.spread })                 // one fund: no "one at a time" rows
    }

    @Test func oneFundAtATimeSavesOrders() {
        let o = BuyingRhythm.options(monthly: 300, funds: [(xetra, 50), (brussels, 50)], tariff: .rebel, info: info, cadences: [1])
        let spread = o.first(where: \.spread)!, one = o.first { !$0.spread }!
        #expect(spread.ordersPerYear == 24)
        #expect(one.ordersPerYear == 12)
        #expect(one.costPerYear < spread.costPerYear)
        // MeDirect has no commission: only the percentage costs, the same for every rhythm.
        let m = BuyingRhythm.options(monthly: 300, funds: [(xetra, 1)], tariff: .medirect, info: info)
        #expect(Set(m.map { ($0.costPercent * 1e6).rounded() }).count == 1)
        #expect(abs(BuyingRhythm.floorPercent(funds: [(xetra, 1)], tariff: .medirect, info: info) - m[0].costPercent) < 1e-9)
    }
}

@Suite struct HistoricalOddsTests {
    func bars(years: Int, perYear growth: Double, dip: (Int, Double)? = nil) -> [Bar] {
        let start = Date(timeIntervalSince1970: 1_262_304_000)   // 2010-01-01
        return (0..<(years * 365)).map { d in
            var p = 100 * pow(1 + growth, Double(d) / 365)
            if let (at, depth) = dip, d >= at && d < at + 200 { p *= 1 - depth * sin(Double(d - at) / 200 * .pi) }
            return Bar(time: start.addingTimeInterval(Double(d) * 86_400), open: p, high: p, low: p, close: p)
        }
    }

    @Test func steadyGrowthNeverLoses() {
        let o = HistoricalOdds.horizons(bars(years: 12, perYear: 0.07))
        #expect(o.map(\.years) == [1, 3, 5, 10])
        #expect(o.allSatisfy { $0.lossShare == 0 })
        #expect(abs(o[0].median - 7) < 0.1)
        #expect(o.last!.independent == 1)
    }

    @Test func aDipShowsAsLosingStretches() {
        let b = bars(years: 6, perYear: 0.05, dip: (700, 0.35))
        let one = HistoricalOdds.horizons(b).first { $0.years == 1 }!
        #expect(one.lossShare > 0)
        #expect(one.worst < 0)
        let d = HistoricalOdds.declines(b, threshold: 20)
        #expect(d.count == 1)
        #expect(d.medianDepth! < -20)
        #expect(d.medianDaysToRecover != nil)
        // Too short for any horizon.
        #expect(HistoricalOdds.horizons(bars(years: 1, perYear: 0.05)).isEmpty)
    }
}

@Suite struct HoldingsTests {
    @Test func readsAnISharesStyleFileWithPreamble() throws {
        let csv = """
        iShares Core MSCI World UCITS ETF
        Fund Holdings as of,"Dec 05, 2026"
        \u{00A0}
        Ticker,Name,Sector,Asset Class,Market Value,Weight (%),Notional Value,Shares,Price,Location,Exchange,Currency,FX Rate,Market Currency
        "NVDA","NVIDIA CORP","Information Technology","Equity","5,000,000.00","5.12","5,000,000.00","1","1","United States","NASDAQ","USD","1","USD"
        "AAPL","APPLE INC","Information Technology","Equity","4,000,000.00","4.80","4,000,000.00","1","1","United States","NASDAQ","USD","1","USD"
        "ASML","ASML HOLDING NV","Information Technology","Equity","1,000,000.00","0.90","1","1","1","Netherlands","Euronext Amsterdam","EUR","1","EUR"

        "The content contained herein is owned or licensed by BlackRock"
        """
        let rows = try HoldingsImport.parse(csv)
        #expect(rows.count == 3)
        #expect(rows[0].name == "NVIDIA CORP")
        #expect(rows[0].weight == 5.12)
        #expect(rows[2].country == "Netherlands")
        #expect(rows[2].currency == "EUR")
        #expect(rows[1].ticker == "AAPL")
    }

    @Test func readsSemicolonsCommaDecimalsAndFractions() throws {
        let csv = "ISIN;Naam;Land;Gewicht\nUS0378331005;Apple Inc;Verenigde Staten;0,0472\nUS5949181045;Microsoft Corp;Verenigde Staten;0,0411\n"
        let rows = try HoldingsImport.parse(csv)
        #expect(rows.count == 2)
        #expect(abs(rows[0].weight - 4.72) < 1e-9)   // fractions to percent
        #expect(rows[0].isin == "US0378331005")
        // A table copied from a page: tabs.
        let pasted = "Name\tCountry\tWeight\nSAP SE\tGermany\t2,10 %\nSiemens AG\tGermany\t1,50 %"
        let p = try HoldingsImport.parse(pasted)
        #expect(p.map(\.weight) == [2.1, 1.5])
        #expect(throws: HoldingsImportError.noTable) { try HoldingsImport.parse("just some text\nwithout a table") }
    }

    @Test func numbers() {
        #expect(HoldingsImport.number("1.234,56") == 1234.56)
        #expect(HoldingsImport.number("1,234.56") == 1234.56)
        #expect(HoldingsImport.number("0,47 %") == 0.47)
        #expect(HoldingsImport.number("-") == nil)
    }

    @Test func xrayAddsUpAndFindsOverlap() {
        let world = FundHoldings(rows: [FundHolding(name: "Apple Inc", sector: "Tech", country: "US", currency: "USD", weight: 50),
                                        FundHolding(name: "SAP SE", sector: "Tech", country: "DE", currency: "EUR", weight: 50)],
                                 date: .now, source: "w")
        let us = FundHoldings(rows: [FundHolding(name: "APPLE INC.", sector: "Tech", country: "US", currency: "USD", weight: 20),
                                     FundHolding(name: "Exxon Mobil Corp", sector: "Energy", country: "US", currency: "USD", weight: 80)],
                              date: .now, source: "u")
        let x = XRay.of(positions: ["w": 1_000, "u": 1_000, "gold": 500], holdings: ["w": world, "u": us])
        #expect(x.covered == 2_000)
        #expect(x.uncovered == 500)
        let apple = x.companies.first { $0.name.lowercased().hasPrefix("apple") }!
        #expect(apple.value == 700)                       // 500 + 200, matched by name
        #expect(apple.funds == ["u", "w"])
        #expect(x.countries.first!.name == "US")
        #expect(abs(x.countries.first!.percent - 75) < 1e-9)
        #expect(x.overlaps.count == 1)
        #expect(abs(x.overlaps[0].percent - 20) < 1e-9)
    }

    @Test func linksByISINAndIssuer() {
        let l = XRay.links(isin: "IE00BLNMYC90", name: "Xtrackers S&P 500 Equal Weight UCITS ETF 1C")
        #expect(l[0].url.absoluteString == "https://www.justetf.com/en/etf-profile.html?isin=IE00BLNMYC90")
        #expect(l[1].title.contains("Xtrackers"))
        #expect(l[1].url.absoluteString.contains("etf.dws.com"))
    }
}
