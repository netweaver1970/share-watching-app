// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct QuotePacingTests {
    /// A Brussels wall-clock time in the week of Wednesday 2 December 2026.
    func at(_ h: Int, _ m: Int, day: Int = 2) -> Date {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Brussels")!
        return c.date(from: DateComponents(year: 2026, month: 12, day: day, hour: h, minute: m))!
    }
    /// The allowance resets at midnight GMT: 01:00 the next day in Brussels in winter.
    func reset(after d: Int = 2) -> Date { at(1, 0, day: d + 1) }

    let etfs = ["VWCE.XETRA", "IWDA.AS", "MEUD.PA"].map { Instrument(symbol: $0, providerID: "p") }
    let apple = Instrument(symbol: "AAPL.US", providerID: "p")
    let euro = Instrument(symbol: "EURUSD.FOREX", providerID: "p")
    func asked(_ d: Date, _ insts: [Instrument]) -> [String: Date] { Dictionary(uniqueKeysWithValues: insts.map { ($0.id, d) }) }

    @Test func markets() {
        #expect(QuotePacing.market(etfs[0]) == .europe)
        #expect(QuotePacing.market(apple) == .us)
        #expect(QuotePacing.market(euro) == nil)
        #expect(QuotePacing.market(Instrument(symbol: "VWCE", exchange: "XETRA", providerID: "p")) == .europe)
    }

    @Test func spreadsTheCallsOverTheDay() {
        // 16 calls above the reserve at the opening, three European ETFs: three are kept for the
        // closing prices, 13 refreshes of 8.5 hours of three listings.
        let p = QuotePacing.plan(etfs, lastAsked: asked(at(8, 0), etfs), lastPoll: nil, spendable: 16,
                                 minimum: 30, now: at(9, 0), reset: reset())
        #expect(Set(p.ask) == Set(etfs.map(\.id)))
        #expect(p.paced)
        #expect(abs(p.interval! - 3 * 8.5 * 3600 / 13) < 1)
        #expect(QuotePacing.note(p)?.contains("about every 1 hour") == true)
        // Ten minutes later nothing is due.
        let q = QuotePacing.plan(etfs, lastAsked: asked(at(9, 0), etfs), lastPoll: at(9, 0), spendable: 13,
                                 minimum: 30, now: at(9, 10), reset: reset())
        #expect(q.ask.isEmpty)
    }

    @Test func plentyOfCallsKeepsTheSetting() {
        let p = QuotePacing.plan(etfs, lastAsked: asked(at(9, 0), etfs), lastPoll: at(9, 0), spendable: 50_000,
                                 minimum: 30, now: at(10, 0), reset: reset())
        #expect(p.interval == 30)
        #expect(!p.paced)
        #expect(QuotePacing.note(p) == nil)
        #expect(p.ask.count == 3)
    }

    @Test func closingPriceOnceAfterTheClose() {
        let lastAsked = asked(at(17, 20), etfs)
        // Before the delayed close comes through: nothing.
        #expect(QuotePacing.plan(etfs, lastAsked: lastAsked, lastPoll: at(17, 20), spendable: 5, minimum: 30,
                                 now: at(17, 40), reset: reset()).ask.isEmpty)
        // Twenty minutes after the close: each listing once.
        #expect(QuotePacing.plan(etfs, lastAsked: lastAsked, lastPoll: at(17, 20), spendable: 5, minimum: 30,
                                 now: at(17, 55), reset: reset()).ask.count == 3)
        // Then not again.
        #expect(QuotePacing.plan(etfs, lastAsked: asked(at(17, 55), etfs), lastPoll: at(17, 20), spendable: 2, minimum: 30,
                                 now: at(19, 0), reset: reset()).ask.isEmpty)
    }

    @Test func closedMarketsWait() {
        // Saturday: what was asked after Friday's close waits; what has no price yet is asked once.
        let friday = asked(at(18, 0, day: 4), etfs)
        #expect(QuotePacing.plan(etfs, lastAsked: friday, lastPoll: at(18, 0, day: 4), spendable: 16, minimum: 30,
                                 now: at(12, 0, day: 5), reset: reset(after: 5)).ask.isEmpty)
        #expect(QuotePacing.plan(etfs, lastAsked: [:], lastPoll: nil, spendable: 16, minimum: 30,
                                 now: at(12, 0, day: 5), reset: reset(after: 5)).ask.count == 3)
        // A US listing waits for New York; the European ones and forex are asked.
        let all = etfs + [apple, euro]
        let p = QuotePacing.plan(all, lastAsked: asked(at(9, 0), all), lastPoll: nil, spendable: 1_000, minimum: 30,
                                 now: at(11, 0), reset: reset())
        #expect(Set(p.ask) == Set((etfs + [euro]).map(\.id)))
    }

    @Test func fewCallsAreKeptForTheClose() {
        let p = QuotePacing.plan(etfs, lastAsked: asked(at(9, 0), etfs), lastPoll: at(9, 0), spendable: 3, minimum: 30,
                                 now: at(12, 0), reset: reset())
        #expect(p.interval == nil)
        #expect(p.ask.isEmpty)
        #expect(QuotePacing.note(p)?.contains("closing prices") == true)
    }
}
