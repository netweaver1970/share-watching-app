// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct EntryCheckTests {
    /// A Brussels wall-clock time on Wednesday 2 December 2026.
    func at(_ h: Int, _ m: Int, day: Int = 2) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Brussels")!
        return c.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }
    let world = Instrument(symbol: "VWCE.XETRA", name: "Vanguard FTSE All-World UCITS ETF", exchange: "XETRA", currency: "EUR", type: "ETF", providerID: "p")
    let europe = Instrument(symbol: "MEUD.PA", name: "Amundi Stoxx Europe 600", exchange: "PA", currency: "EUR", type: "ETF", providerID: "p")
    let apple = Instrument(symbol: "AAPL.US", name: "Apple Inc", exchange: "US", currency: "USD", type: "Common Stock", providerID: "p")

    @Test func timing() {
        #expect(EntryCheck.timing(world, now: at(16, 0)).tone == .good)                    // Europe and New York
        #expect(EntryCheck.timing(world, now: at(11, 0)).tone == .neutral)                 // US fund before New York opens
        #expect(EntryCheck.timing(europe, now: at(11, 0)).tone == .good)
        #expect(EntryCheck.timing(world, now: at(9, 5)).title == "Just after the opening")
        #expect(EntryCheck.timing(world, now: at(17, 20)).title == "Just before the close")
        #expect(EntryCheck.timing(world, now: at(20, 0)).tone == .caution)                 // only US open
        #expect(EntryCheck.timing(world, now: at(12, 0, day: 5)).tone == .caution)         // Saturday
        #expect(EntryCheck.timing(apple, now: at(20, 0)).tone == .good)                    // a US listing in New York hours
        #expect(EntryCheck.timing(apple, now: at(11, 0)).tone == .caution)
    }

    @Test func holdsUS() {
        #expect(EntryCheck.holdsUS(world))
        #expect(EntryCheck.holdsUS(Instrument(symbol: "CSPX.AS", name: "iShares Core S&P 500 UCITS ETF", providerID: "p")))
        #expect(!EntryCheck.holdsUS(europe))
        #expect(!EntryCheck.holdsUS(Instrument(symbol: "X", name: "Usual Suspects Fund", providerID: "p")))
    }

    func bars(_ closes: [Double], end: Date) -> [Bar] {
        closes.enumerated().map { i, c in
            Bar(time: end.addingTimeInterval(Double(i - closes.count + 1) * 86_400), open: c, high: c * 1.01, low: c * 0.99, close: c)
        }
    }

    @Test func rangeAndAverage() {
        let now = at(16, 0)
        // 300 days rising from 100 to 129.9, then today at 117 (10% below the high).
        let b = bars((0..<300).map { 100 + Double($0) * 0.1 }, end: now)
        let hi = 129.9 * 1.01
        let c = EntryCheck.make(world, price: 117, previousClose: 120, bars: b, now: now, spreadPercent: 0.1, feesPercent: 1.2)
        let titles = c.lines.map(\.title)
        #expect(titles.contains { $0.hasSuffix("below its 10-month high") })
        let r = EntryCheck.range(117, bars: b, now: now, currency: "EUR")!
        #expect(r.title == EntryCheck.plain((1 - 117 / hi) * 100) + "% below its 10-month high")
        let ma = (100..<300).map { 100 + Double($0) * 0.1 }.reduce(0, +) / 200
        #expect(EntryCheck.average(117, bars: b, currency: "EUR").title == EntryCheck.plain(abs(117 / ma - 1) * 100) + "% below its 200-day average")
        #expect(titles.contains("Moved " + EntryCheck.signed(-2.5) + " today"))
        #expect(c.lines.first { $0.title.hasPrefix("Fees") }?.tone == .caution)
        #expect(c.lines.first { $0.title.hasPrefix("Spread") }?.tone == .good)
    }

    @Test func shortHistory() {
        let now = at(16, 0)
        let b = bars([10, 11, 12], end: now)
        let c = EntryCheck.make(europe, price: 12, previousClose: nil, bars: b, now: now, spreadPercent: 0.6, feesPercent: nil)
        #expect(!c.lines.contains { $0.title.contains("high") })                  // fewer than 20 days: no range
        #expect(c.lines.contains { $0.title == "No 200-day average yet" })
        #expect(c.lines.first { $0.title.hasPrefix("Spread") }?.tone == .caution)
        #expect(!c.lines.contains { $0.title.hasPrefix("Fees") })
    }

    @Test func atTheHigh() {
        let now = at(16, 0)
        let b = bars((0..<400).map { 50 + Double($0) * 0.1 }, end: now)
        #expect(EntryCheck.range(b.last!.high, bars: b, now: now, currency: "EUR")?.title == "At its 52-week high")
    }
}

@Suite struct LiveSpreadTests {
    @Test func spreadFromBidAndAsk() {
        let q = Quote(symbol: "1:Etf", price: 100, bid: 99.95, ask: 100.05)
        #expect(abs(q.spreadPercent! - 0.1) < 1e-9)
        #expect(Quote(symbol: "x", price: 1).spreadPercent == nil)
        let inst = Instrument(symbol: "X", name: "Europe", providerID: "p")
        let c = EntryCheck.make(inst, price: 100, previousClose: nil, bars: [], now: .now, spreadPercent: 0.5, feesPercent: nil, liveSpread: 0.1)
        #expect(c.lines.contains { $0.title == "Spread " + EntryCheck.plain(0.1) + "% now" && $0.tone == .good })
    }
}
