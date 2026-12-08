// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct JournalEditingTests {
    let inst = Instrument(symbol: "AAA", name: "A", providerID: "demo")

    @Test func saveAddsThenReplaces() {
        var d = AppData.initial
        let old = JournalEntry(kind: .note, instrument: nil, price: nil, why: "old")
        d.saveJournal(old)
        var e = JournalEntry(kind: .buy, instrument: inst, price: 10, why: "cheap")
        d.saveJournal(e)
        #expect(d.journal.map(\.why) == ["cheap", "old"])
        e.why = "cheap and good"
        d.saveJournal(e)
        #expect(d.journal.map(\.why) == ["cheap and good", "old"])
        d.deleteJournal(old.id)
        #expect(d.journal.count == 1)
    }

    @Test func reviewNeedsTextAndEndsTheDueState() {
        var d = AppData.initial
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let e = JournalEntry(date: start, kind: .buy, instrument: inst, price: 10, why: "x",
                             reviewDate: JournalEntry.reviewDate(months: 1, from: start))
        d.saveJournal(e)
        let later = start.addingTimeInterval(60 * 86_400)
        #expect(d.journal[0].due(at: later))
        d.reviewJournal(e.id, lookingBack: "   ", at: later)
        #expect(d.journal[0].reviewed == nil)
        d.reviewJournal(e.id, lookingBack: " Right call \n", at: later)
        #expect(d.journal[0].reviewed == later && d.journal[0].lookingBack == "Right call")
        #expect(!d.journal[0].due(at: later))
    }

    @Test func postponeAsksAgainInAMonth() {
        var d = AppData.initial
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let e = JournalEntry(date: start, kind: .hold, instrument: inst, price: 10, why: "x", reviewDate: start)
        d.saveJournal(e)
        let now = start.addingTimeInterval(86_400)
        d.postponeJournal(e.id, from: now)
        #expect(!d.journal[0].due(at: now))
        #expect(d.journal[0].due(at: now.addingTimeInterval(32 * 86_400)))
    }

    @Test func setInstrumentMovesSymbolNameAndPrice() {
        var e = JournalEntry(kind: .note, instrument: nil, price: nil, why: "x")
        e.setInstrument(inst, price: 12)
        #expect(e.instrumentID == inst.id && e.symbol == "AAA" && e.name == "A" && e.price == 12)
        e.setInstrument(nil, price: nil)
        #expect(e.instrumentID == nil && e.symbol.isEmpty && e.price == nil)
    }
}
