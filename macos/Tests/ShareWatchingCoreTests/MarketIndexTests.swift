// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct MarketIndexTests {
    func day(_ d: Int, hour: Int = 0) -> Date {
        Calendar.utcGregorian.date(from: DateComponents(year: 2026, month: 12, day: d, hour: hour))!
    }
    func bar(_ t: Date, _ c: Double) -> Bar { Bar(time: t, open: c, high: c, low: c, close: c) }

    @Test func catalogAndTypedSymbols() {
        #expect(MarketIndex.resolve("dax")?.saxoCFD.contains("Germany 40") == true)
        #expect(MarketIndex.resolve("cac40")?.eodhd == "FCHI.INDX")
        #expect(MarketIndex.resolve("eodhd:OMXS30.INDX")?.eodhd == "OMXS30.INDX")
        #expect(MarketIndex.resolve("eodhd:") == nil)
        #expect(MarketIndex.resolve("nope") == nil)
        #expect(Set(MarketIndex.all.map(\.id)).count == MarketIndex.all.count)
        #expect(MarketIndex.all.allSatisfy { MarketIndex.regions.contains($0.region) })
    }

    @Test func dailyBarsMatchByDay() {
        // The fund is stamped at midnight, the index at its close: the same day still matches.
        let fund = [1, 2, 3, 4].map { bar(day($0), 100) }
        let index = [bar(day(1, hour: 21), 5000), bar(day(2, hour: 21), 5100), bar(day(4, hour: 21), 5200)]
        let v = IndexAlign.asOf(fund, index: index, maxGap: IndexAlign.maxGap(barSeconds: 86_400), daily: true)
        #expect(v == [5000, 5100, 5100, 5200])   // a holiday of the index takes the day before
    }

    @Test func intradayBarsTakeTheLastLevel() {
        let t0 = day(7, hour: 9)
        let fund = (0..<4).map { bar(t0.addingTimeInterval(Double($0) * 300), 100) }
        let index = [bar(t0.addingTimeInterval(-60), 7000), bar(t0.addingTimeInterval(600), 7010)]
        let v = IndexAlign.asOf(fund, index: index, maxGap: IndexAlign.maxGap(barSeconds: 300), daily: false)
        #expect(v == [7000, 7000, 7010, 7010])
        // An index that closed long before has no level.
        let old = [bar(t0.addingTimeInterval(-86_400), 7000)]
        #expect(IndexAlign.asOf(fund, index: old, maxGap: IndexAlign.maxGap(barSeconds: 300), daily: false).allSatisfy { $0 == nil })
    }

    @Test func rebasedStartsAtThePrice() {
        let levels: [Double?] = [nil, 5000, 5500, 4500]
        let closes: [Double] = [90, 100, 105, 95]
        #expect(IndexAlign.rebased(levels, closes: closes, from: 0) == [nil, 100, 110, 90])
        let k: Double = 105.0 / 5500.0
        let expected: [Double?] = [nil, 5000 * k, 105, 4500 * k]
        let fromSecond = IndexAlign.rebased(levels, closes: closes, from: 2)
        #expect(zip(fromSecond, expected).allSatisfy { a, b in a == nil ? b == nil : abs(a! - b!) < 1e-9 })
        #expect(abs(IndexAlign.change(levels, in: 0..<4)! + 10) < 1e-9)
        #expect(IndexAlign.change([nil, nil], in: 0..<2) == nil)
    }

    @Test func indicatorDrawsTheLevels() {
        var s = IndicatorSpec(kind: .marketIndex)
        s.index = "sp500"
        #expect(s.label == "S&P 500")
        #expect(s.kind.overlay)
        let fund = [1, 2, 3].map { bar(day($0), 100) }
        let out = IndicatorEngine.compute(s, bars: fund, external: ["sp500": [bar(day(1), 6000), bar(day(2), 6100), bar(day(3), 6200)]])
        #expect(out.lines.first?.values == [6000, 6100, 6200])
        // Without its bars (not loaded, or none found): an empty line, no crash.
        #expect(IndicatorEngine.compute(s, bars: fund).lines.first?.values == [nil, nil, nil])
    }

    @Test func saxoPicksTheIndexByName() {
        func found(_ name: String, _ uic: String) -> (Instrument, SaxoPriceProvider.SaxoKey) {
            (Instrument(symbol: uic, name: name, providerID: "s"), SaxoPriceProvider.SaxoKey(uic: uic, assetType: "StockIndex"))
        }
        let rows = [found("CAC 40 Futures", "1"), found("CAC 40", "2"), found("CAC Mid 60", "3")]
        #expect(SaxoPriceProvider.bestIndex(rows, name: "CAC 40")?.uic == "2")
        #expect(SaxoPriceProvider.bestIndex([found("Dow Jones Industrial Average", "9")], name: "Dow Jones Industrial")?.uic == "9")
        #expect(SaxoPriceProvider.bestIndex([], name: "DAX") == nil)
        // A CFD by its name or Saxo's symbol; another index is never taken instead.
        let cfds = [(Instrument(symbol: "US500.I", name: "US 500", providerID: "s"), SaxoPriceProvider.SaxoKey(uic: "4913", assetType: "CfdOnIndex")),
                    (Instrument(symbol: "USNAS100.I", name: "US Tech 100 NAS", providerID: "s"), SaxoPriceProvider.SaxoKey(uic: "4912", assetType: "CfdOnIndex"))]
        #expect(SaxoPriceProvider.bestIndex(cfds, name: "US 500")?.uic == "4913")
        #expect(SaxoPriceProvider.bestIndex(cfds, name: "USNAS100")?.uic == "4912")
        #expect(SaxoPriceProvider.bestIndex(cfds, name: "Germany 40") == nil)
        #expect(SaxoPriceProvider.bestIndex(rows, name: "DAX") == nil)
    }

    @Test func saxoWholeListPicksByAnyName() {
        func cfd(_ sym: String, _ name: String, _ uic: String) -> (Instrument, SaxoPriceProvider.SaxoKey) {
            (Instrument(symbol: sym, name: name, providerID: "s"), SaxoPriceProvider.SaxoKey(uic: uic, assetType: "CfdOnIndex"))
        }
        let list = [cfd("US500.I", "US 500", "1"), cfd("UK100.I", "UK 100 Cash", "2"), cfd("GER40.I", "Germany 40", "3"),
                    cfd("TECDAX.I", "TecDAX", "4"), cfd("BELG20.I", "Belgium 20", "5")]
        #expect(SaxoPriceProvider.pickIndex(list, names: ["UK 100", "UK100"])?.uic == "2")      // by Saxo's symbol
        #expect(SaxoPriceProvider.pickIndex(list, names: ["Belgium 20", "BEL20"])?.uic == "5")
        #expect(SaxoPriceProvider.pickIndex(list, names: ["Germany 40"])?.uic == "3")
        #expect(SaxoPriceProvider.pickIndex(list, names: ["DAX"]) == nil)                        // not TecDAX
        #expect(SaxoPriceProvider.pickIndex(list, names: ["France 40", "FRA40"]) == nil)
        let ix = MarketIndex.resolve("bel20")!
        #expect(ix.saxoCFD.contains("Belgium 20"))
    }
}
