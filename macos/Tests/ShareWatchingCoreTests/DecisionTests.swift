// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct StressTestTests {
    let covid = StressScenario.all.first { $0.id == "covid" }!
    func day(_ y: Int, _ m: Int, _ d: Int) -> Date { Calendar.utcGregorian.date(from: DateComponents(year: y, month: m, day: d))! }
    /// Daily closes: 100 until the start, a straight fall to `low` at the end, back up over `upDays`.
    func path(low: Double, upDays: Int, from: Date) -> [Bar] {
        var out: [Bar] = []
        var d = from
        let fallDays = Int(covid.end.timeIntervalSince(covid.start) / 86_400)
        var i = 0
        while d <= covid.end.addingTimeInterval(Double(upDays + 30) * 86_400) {
            let p: Double
            if d <= covid.start { p = 100 }
            else if d <= covid.end { p = 100 - (100 - low) * Double(i) / Double(fallDays) }
            else { p = min(100 + 5, low + (100 - low) * Double(Int(d.timeIntervalSince(covid.end) / 86_400)) / Double(upDays)) }
            if d > covid.start { i += 1 }
            out.append(Bar(time: d, open: p, high: p, low: p, close: p))
            d = d.addingTimeInterval(86_400)
        }
        return out
    }

    @Test func halfInAFallingFundHalfCash() {
        let bars = path(low: 60, upDays: 120, from: day(2019, 1, 1))
        let r = StressTest.run(covid, holdings: [StressHolding(id: "etf", value: 1_000, bars: bars),
                                                 StressHolding(id: "cash", value: 1_000, bars: [], isCash: true)])!
        #expect(abs(r.fall - -20) < 1)                   // about 40% down on half
        #expect(abs(r.fallValue - -400) < 20)
        #expect(Calendar.utcGregorian.isDate(r.trough, inSameDayAs: covid.end))
        #expect(r.recovered != nil)
        #expect((r.monthsToRecover ?? 0) >= 3)
        #expect(r.covered == 2_000)
    }

    @Test func tooYoungFundsAreLeftOutOrProxied() {
        let young = path(low: 60, upDays: 60, from: day(2020, 3, 1))     // starts after the high
        let r = StressTest.run(covid, holdings: [StressHolding(id: "new", value: 500, bars: young),
                                                 StressHolding(id: "old", value: 500, bars: path(low: 70, upDays: 60, from: day(2019, 1, 1)), proxy: "S&P 500")])!
        #expect(r.missing == ["new"])
        #expect(r.proxies["old"] == "S&P 500")
        #expect(StressTest.run(covid, holdings: [StressHolding(id: "new", value: 500, bars: young)]) == nil)
    }

    @Test func proxiesFromTheName() {
        func inst(_ n: String) -> Instrument { Instrument(symbol: "X", name: n, providerID: "p") }
        #expect(StressTest.proxy(for: inst("Xtrackers S&P 500 Equal Weight UCITS ETF 1C")) == "sp500")
        #expect(StressTest.proxy(for: inst("Amundi Stoxx Europe 600 UCITS ETF")) == "stoxx600")
        #expect(StressTest.proxy(for: inst("Vanguard FTSE All-World UCITS ETF")) == "sp500")
        #expect(StressTest.proxy(for: inst("iShares Physical Gold ETC")) == nil)
    }
}

@Suite struct JournalTests {
    let inst = Instrument(symbol: "XDEW.XETRA", name: "Xtrackers S&P 500 EW", providerID: "p")

    @Test func dueAndChange() {
        let past = Date(timeIntervalSinceNow: -40 * 86_400)
        var e = JournalEntry(date: past, kind: .buy, instrument: inst, price: 100, why: "Cheaper after a fall",
                             reviewDate: JournalEntry.reviewDate(months: 1, from: past))
        #expect(e.due())
        #expect(e.change(now: 110)! > 9.99)
        e.reviewed = .now
        #expect(!e.due())
        let s = JournalStats.summary([e, JournalEntry(kind: .note, instrument: nil, price: nil, why: "x")]) { _ in 105 }
        #expect(s.written == 2 && s.reviewed == 1 && s.priced == 1 && s.higher == 1)
    }

    @Test func survivesTheDataFile() throws {
        var d = AppData.initial
        d.journal = [JournalEntry(kind: .sell, instrument: inst, price: 112.4, why: "Rebalance", changeMind: "x", reviewDate: .now)]
        let back = try JSONDecoder().decode(AppData.self, from: JSONEncoder().encode(d))
        #expect(back.journal == d.journal)
    }
}

@Suite struct EntryCheckAdditionsTests {
    @Test func allocationMovesTowardOrAwayFromTheTarget() {
        let l = EntryCheck.allocation(id: "a", symbol: "A", values: ["a": 200, "b": 800], amount: 300, target: 40)!
        #expect(l.tone == .good)
        #expect(l.title.contains("20") && l.title.contains("38"))
        let away = EntryCheck.allocation(id: "a", symbol: "A", values: ["a": 500, "b": 500], amount: 1_000, target: 50)!
        #expect(away.tone == .caution)
        #expect(EntryCheck.allocation(id: "a", symbol: "A", values: [:], amount: 0, target: nil) == nil)
    }

    @Test func declineFromTheHighestClose() {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        func close(_ i: Int) -> Double {
            if i < 100 { return 100 + Double(i) }
            if i < 200 { return 200 - Double(i - 100) * 0.8 }
            return 120 + Double(i - 200) * 0.5
        }
        var bars: [Bar] = []
        for i in 0..<300 {
            let c = close(i)
            bars.append(Bar(time: start.addingTimeInterval(Double(i) * 86_400), open: c, high: c, low: c, close: c))
        }
        let l = EntryCheck.decline(150, bars: bars, currency: "EUR")!
        #expect(l.title.hasPrefix("25"))      // 199 → 150: 24.6%
        #expect(EntryCheck.decline(150, bars: Array(bars.prefix(10)), currency: "EUR") == nil)
    }
}
