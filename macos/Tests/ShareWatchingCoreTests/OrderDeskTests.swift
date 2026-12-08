// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

/// A stand-in for the app the desk serves: data, one price, no rates.
@MainActor final class DeskHost: OrderDeskHost {
    var data = AppData.initial
    let secrets: any SecretStore = MemorySecretStore()
    var price: Double? = 100
    func latestPrice(_ inst: Instrument) -> Double? { price }
    func latestQuote(_ id: String) -> Quote? { nil }
    func convert(_ amount: Double, from: String, to: String, on date: Date?) -> Double? { from == to || from.isEmpty ? amount : nil }
    func fxFactor(_ currency: String, on date: Date?) -> Double? { 1 }
    var portfolioPositions: [Position] { [] }
    func holdingValues() -> [String: Double] { [:] }
    var effectiveTargets: [String: Double] { [:] }
}

@MainActor @Suite struct OrderDeskTests {
    let inst = Instrument(symbol: "VWCE.XETRA", name: "Vanguard FTSE All-World", exchange: "XETRA", currency: "EUR", providerID: "p")

    func setUp(book: Bool = true) -> (DeskHost, OrderDesk, BrokerConfiguration) {
        let host = DeskHost()
        var c = BrokerConfiguration(id: "sim", kind: BrokerRegistry.practice, name: "Practice", values: ["startingCash": "5000"])
        c.addToPortfolio = book
        host.data.brokers = [c]
        host.data.brokerOrders = []
        host.data.transactions = []
        return (host, OrderDesk(host: host), c)
    }

    func request(_ side: OrderSide = .buy, qty: Double) -> OrderRequest {
        OrderRequest(instrument: inst, brokerInstrument: BrokerInstrument(ref: inst.id, symbol: "VWCE"), side: side, quantity: qty,
                     type: .market, isin: "IE00BK5BQT80", estimatedFees: 0)
    }

    @Test func practiceBuyFillsAndIsBooked() async throws {
        let (host, desk, c) = setUp()
        let o = try await desk.place(request(qty: 10), via: c)
        #expect(o.status == .filled)
        #expect(host.data.brokerOrders.count == 1)
        #expect(host.data.transactions.count == 1 && host.data.transactions.first?.broker == nil)
        let cash = try #require(desk.practiceCash(c))
        #expect(abs(cash - 4000) < 0.01)
        #expect(desk.sellable(inst, broker: c, practice: true) == 10)
        desk.orderTask?.cancel()
    }

    @Test func ordersItCannotPlaceAreRefusedBeforeSending() async throws {
        let (host, desk, c) = setUp()
        await #expect(throws: TradeError.self) { try await desk.place(request(.sell, qty: 1), via: c) }
        await #expect(throws: TradeError.self) { try await desk.place(request(qty: 60), via: c) }   // 6000 > 5000 cash
        await #expect(throws: TradeError.self) { try await desk.place(request(qty: 0), via: c) }
        #expect(host.data.brokerOrders.isEmpty)
    }

    @Test func notBookedWhenTheBrokerDoesNotBook() async throws {
        let (host, desk, c) = setUp(book: false)
        _ = try await desk.place(request(qty: 2), via: c)
        #expect(host.data.transactions.isEmpty)
        let id = try #require(host.data.brokerOrders.first?.id)
        desk.removeOrder(id)
        #expect(host.data.brokerOrders.first?.hidden == true)
        // Hidden orders still count: the practice holding stays.
        #expect(desk.sellable(inst, broker: c, practice: true) == 2)
    }
}
