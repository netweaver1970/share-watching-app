// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct WatchlistEditingTests {
    let a = Instrument(symbol: "AAA", name: "A", providerID: "demo")
    let b = Instrument(symbol: "BBB", name: "B", providerID: "demo")

    @Test func addsOnceToTheChosenOrFirstList() {
        var d = AppData.initial
        let second = d.newWatchlist()
        #expect(d.watchlists.last?.name == "Watchlist 2")
        let added = d.addToWatchlist(a, list: second), again = d.addToWatchlist(a, list: second)
        #expect(added && !again)
        #expect(d.watchlists[1].items.map(\.id) == [a.id])
        let firstCount = d.watchlists[0].items.count
        d.addToWatchlist(b, list: UUID())  // a list that is gone: the first
        #expect(d.watchlists[0].items.count == firstCount + 1)
    }

    @Test func addsAListWhenThereIsNone() {
        var d = AppData.initial
        d.watchlists = []
        d.addToWatchlist(a)
        #expect(d.watchlists.count == 1 && d.watchlists[0].items.map(\.id) == [a.id])
    }

    @Test func removingForgetsTargetsUnlessStillKnown() {
        var d = AppData.initial
        let l1 = d.watchlists[0].id, l2 = d.newWatchlist()
        d.addToWatchlist(a, list: l1)
        d.addToWatchlist(a, list: l2)
        d.targets[a.id] = 20
        d.compareIDs = [a.id]
        let first = d.removeFromWatchlist(a.id, list: l1)
        #expect(first.isEmpty && d.targets[a.id] == 20)
        let second = d.removeFromWatchlist(a.id, list: l2)
        #expect(second == [a.id])
        #expect(d.targets[a.id] == nil && d.compareIDs == [])
    }

    @Test func aHeldSymbolStaysKnown() {
        var d = AppData.initial
        d.addToWatchlist(a)
        d.transactions = [Trade(date: .now, kind: .buy, instrument: a, quantity: 1, price: 10)]
        d.targets[a.id] = 5
        let gone = d.removeFromWatchlist(a.id, list: d.watchlists[0].id)
        #expect(gone.isEmpty)
        #expect(d.targets[a.id] == 5)
    }

    @Test func deleteKeepsTheLastListAndRenameKeepsAName() {
        var d = AppData.initial
        let only = d.watchlists[0].id
        let none = d.deleteWatchlist(only)
        #expect(none.isEmpty && d.watchlists.count == 1)
        d.renameWatchlist(only, to: "  ")
        #expect(d.watchlists[0].name == "Watchlist")
        d.renameWatchlist(only, to: " Tech ")
        #expect(d.watchlists[0].name == "Tech")
        let other = d.newWatchlist()
        d.addToWatchlist(b, list: other)
        let gone = d.deleteWatchlist(other)
        #expect(gone == [b.id])
    }
}
