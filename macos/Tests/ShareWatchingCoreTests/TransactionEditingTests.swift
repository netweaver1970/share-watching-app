// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct TransactionEditingTests {
    let inst = Instrument(symbol: "AAA", name: "A", currency: "EUR", providerID: "demo")
    func day(_ n: Double) -> Date { Date(timeIntervalSince1970: 1_700_000_000 + n * 86_400) }

    @Test func saveReplaceDeleteAndBank() {
        var d = AppData.initial
        d.transactions = []
        let bank = d.addBank(name: "My Bank")
        var t = Trade(date: day(0), kind: .buy, instrument: inst, quantity: 2, price: 10, broker: bank)
        d.saveTransaction(t)
        t.quantity = 3
        d.saveTransaction(t)
        #expect(d.transactions.count == 1 && d.transactions[0].quantity == 3)
        #expect(d.defaultBank == bank && d.bankOfBuys(inst) == bank)
        d.setBank(nil, for: [t.id])
        #expect(d.transactions[0].broker == nil)
        d.deleteTransactions([t.id])
        #expect(d.transactions.isEmpty)
    }

    @Test func banksResolveByIdOrNameAndAddUnknownOnes() {
        var d = AppData.initial
        let n = d.tariffs.count
        let a = d.addBank(name: "Same")
        let b = d.addBank(name: "same")
        #expect(d.bank(b)?.name == "same 2")
        #expect(d.resolveBank(a) == a)
        #expect(d.resolveBank(" SAME ") == a)
        let c = d.resolveBank("Elsewhere")
        #expect(d.bank(c)?.name == "Elsewhere" && d.tariffs.count == n + 3)
    }

    @Test func switchingKindMovesBetweenSecurityAndCash() {
        var d = AppData.initial
        d.baseCurrency = "EUR"
        let bank = d.addBank(name: "B")
        d.transactions = [Trade(date: day(0), kind: .buy, instrument: inst, quantity: 1, price: 10, broker: bank)]
        var t = Trade(date: day(1), kind: .buy, instrument: inst, quantity: 5, price: 12)
        var last: Instrument?
        t.switchKind(to: .deposit, in: d, lastSecurity: &last)
        #expect(t.instrument.isCash && t.instrument.currency == "EUR" && t.quantity == 1 && last?.id == inst.id)
        t.switchKind(to: .sell, in: d, lastSecurity: &last)
        #expect(t.instrument.id == inst.id && t.broker == bank)
        t.quantity = 1
        t.switchKind(to: .split, in: d, lastSecurity: &last)
        #expect(t.quantity == 2 && t.price == 0)
    }

    @Test func canSaveNeedsASecurityAndAQuantity() {
        var t = Trade(date: day(0), kind: .buy, instrument: Instrument(symbol: "", providerID: "demo"), quantity: 1, price: 1)
        #expect(!t.canSave)
        t.instrument = inst
        t.quantity = 0
        #expect(!t.canSave)
        t.kind = .dividend
        #expect(t.canSave)
    }

    @Test func csvRoundTripAddsOnlyNewRows() throws {
        var d = AppData.initial
        let bank = d.addBank(name: "Roundtrip Bank")
        d.transactions = [Trade(date: day(0), kind: .buy, instrument: inst, quantity: 2, price: 10, broker: bank),
                          Trade(date: day(3), kind: .sell, instrument: inst, quantity: 1, price: 12, broker: bank)]
        let csv = d.transactionsCSV()
        var other = AppData.initial
        other.transactions = []
        let first = try other.importTransactions(csv: csv)
        #expect(first.added == 2 && first.read == 2)
        #expect(other.bank(other.transactions[0].broker)?.name == "Roundtrip Bank")
        let again = try other.importTransactions(csv: csv)
        #expect(again.added == 0 && other.transactions.count == 2)
    }
}
