// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

/// Answers Saxo requests from a table (path → JSON) and keeps what was sent.
actor SaxoFake {
    var sent: [URLRequest] = []
    var answers: [String: (Int, String)] = [:]
    func set(_ path: String, _ body: String, status: Int = 200) { answers[path] = (status, body) }
    func answer(_ r: URLRequest) -> (Data, Int) {
        sent.append(r)
        let path = r.url!.path
        let hit = answers.keys.sorted { $0.count > $1.count }.first { path.hasSuffix($0) }
        let (s, b) = hit.flatMap { answers[$0] } ?? (404, "{}")
        return (Data(b.utf8), s)
    }
    func bodyData(_ path: String) -> Data? { sent.last { $0.url!.path.hasSuffix(path) }.flatMap { $0.httpBody } }
    nonisolated func body(_ path: String) async -> [String: Any]? {
        await bodyData(path).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }
}

final class PriceBox: @unchecked Sendable {
    var price: Double?
    var now = Date(timeIntervalSince1970: 1_796_299_200)   // 2026-12-03 12:00 GMT
}

@Suite struct BrokerTests {
    let inst = Instrument(symbol: "VWCE.XETRA", name: "Vanguard FTSE All-World", exchange: "XETRA", currency: "EUR", providerID: "p")

    func request(_ side: OrderSide = .buy, qty: Double = 10, type: OrderType = .market, limit: Double? = nil,
                 ref: String = "p:VWCE.XETRA", fees: Double? = 2) -> OrderRequest {
        OrderRequest(instrument: inst, brokerInstrument: BrokerInstrument(ref: ref, symbol: "VWCE"), side: side, quantity: qty,
                     type: type, limitPrice: limit, isin: "IE00BK5BQT80", estimatedFees: fees)
    }

    func practice(_ box: PriceBox) -> SimulatedBroker {
        SimulatedBroker(config: BrokerConfiguration(id: "sim", kind: BrokerRegistry.practice, name: "Practice"),
                        settings: ProviderSettings(values: ["startingCash": "5000"]),
                        context: BrokerContext(secrets: MemorySecretStore(), price: { _ in box.price }, now: { box.now }))
    }

    @Test func practiceMarketOrderFillsAtTheLatestPrice() async throws {
        let box = PriceBox(); box.price = 120
        let b = practice(box)
        let u = try await b.place(request(), reference: "R1")
        #expect(u.status == .filled && u.filledQuantity == 10 && u.averagePrice == 120 && u.fees == 2)
        box.price = nil
        await #expect(throws: BrokerError.noPrice("VWCE.XETRA")) { try await b.place(request(), reference: "R1") }
    }

    @Test func practiceLimitOrderWaitsForItsPriceAndEndsWithTheDay() async throws {
        let box = PriceBox(); box.price = 120
        let b = practice(box)
        let r = request(type: .limit, limit: 115)
        var o = BrokerOrder(brokerID: "sim", brokerName: "Practice", practice: true, request: r, status: .working, created: box.now)
        OrderBook.apply(try await b.place(r, reference: "R1"), to: &o, at: box.now)
        #expect(o.status == .working && o.fills.isEmpty)
        box.price = 114
        let added = OrderBook.apply(try await b.update(o), to: &o, at: box.now)
        #expect(o.status == .filled && added.count == 1 && added[0].price == 114)
        // A sell limit over the price waits; the next day it has expired.
        let s = request(.sell, type: .limit, limit: 130)
        var o2 = BrokerOrder(brokerID: "sim", brokerName: "Practice", practice: true, request: s, status: .working, created: box.now)
        OrderBook.apply(try await b.place(s, reference: "R1"), to: &o2, at: box.now)
        #expect(o2.status == .working)
        box.now = box.now.addingTimeInterval(86_400)
        OrderBook.apply(try await b.update(o2), to: &o2, at: box.now)
        #expect(o2.status == .expired && o2.fills.isEmpty)
    }

    @Test func runningTotalsBecomeFills() {
        var o = BrokerOrder(brokerID: "x", brokerName: "X", practice: false, request: request(qty: 10, fees: 4), status: .working)
        // 4 at 100, then 10 in all at an average of 103: the next 6 were at 105.
        OrderBook.apply(OrderUpdate(status: .partiallyFilled, filledQuantity: 4, averagePrice: 100), to: &o, at: .now)
        let more = OrderBook.apply(OrderUpdate(status: .partiallyFilled, filledQuantity: 10, averagePrice: 103), to: &o, at: .now)
        #expect(o.fills.count == 2 && abs(more[0].price - 105) < 1e-9)
        #expect(o.status == .filled)
        // Without fees from the broker, the estimate is shared over the fills.
        #expect(abs(o.fees - 4) < 1e-9 && abs(o.fills[0].fees - 1.6) < 1e-9)
        // The same totals again add nothing.
        #expect(OrderBook.apply(OrderUpdate(status: .filled, filledQuantity: 10, averagePrice: 103), to: &o, at: .now).isEmpty)
        let t = OrderBook.trade(o.fills[1], of: o)
        #expect(t.kind == .buy && t.quantity == 6 && t.instrument == inst)
    }

    @Test func practiceHoldingsCashAndReservations() {
        var buy = BrokerOrder(brokerID: "sim", brokerName: "P", practice: true, request: request(qty: 10, fees: 1), status: .working)
        OrderBook.record(OrderFill(date: .now, quantity: 10, price: 100, fees: 1), in: &buy)
        var sell = BrokerOrder(brokerID: "sim", brokerName: "P", practice: true, request: request(.sell, qty: 4), status: .working)
        OrderBook.record(OrderFill(date: .now, quantity: 4, price: 110, fees: 1), in: &sell)
        let open = BrokerOrder(brokerID: "sim", brokerName: "P", practice: true, request: request(.sell, qty: 3, type: .limit, limit: 150), status: .working)
        let other = BrokerOrder(brokerID: "real", brokerName: "R", practice: false, request: request(qty: 99), status: .working)
        let all = [buy, sell, open, other]
        #expect(OrderBook.holdings(all, broker: "sim") == [inst.id: 6])
        #expect(OrderBook.cashFlows(all, broker: "sim", account: "EUR") == ["EUR": -1000 - 1 + 440 - 1])
        #expect(OrderBook.reserved(all, broker: "sim", instrument: inst.id).units == 3)
        #expect(buy.status == .filled && sell.status == .filled)
    }

    @Test func ticketSaysWhatToTypeAndNeedsTheISIN() async throws {
        let b = try BrokerRegistry.shared.make(TicketBroker.medirect, context: BrokerContext(secrets: MemorySecretStore()))
        #expect(!b.capabilities.placesOrders && b.capabilities.durations == [.day] && b.capabilities.needsISIN)
        let t = try #require(b.ticket(request(type: .limit, limit: 112.5)))
        #expect(t.text.contains("ISIN: IE00BK5BQT80") && t.text.contains("Limit price: \(112.5.formatted(.number.precision(.fractionLength(0...6)))) EUR") && t.text.contains("Exchange: Xetra"))
        #expect(t.url?.host() == "www.medirect.be")
        #expect(try await b.place(request(), reference: "R1").status == .ticket)
        var noISIN = request(); noISIN.isin = nil
        #expect(try await !b.check(noISIN).ok)
        await #expect(throws: BrokerError.self) { try await b.place(noISIN, reference: "R1") }
    }

    @Test func pkceChallengeIsTheBase64urlSHA256OfTheVerifier() {
        // Computed independently: base64url(sha256(verifier)) without padding (Python hashlib).
        #expect(SaxoAuth.challenge("dBjftJeZ4CVP-mJ92K9qXbn8yK0Erw8n9g0ZoXxYrNw") == "dTnwofaa9APHsHP37-UU3nQACW8SBYRdVNU041ETQEg")
        let v = SaxoAuth.makeVerifier()
        #expect(v.count == 43 && !v.contains("=") && !v.contains("+") && !v.contains("/"))
        let u = SaxoAuth.authorizeURL(live: false, appKey: "abc", redirect: URL(string: "http://localhost:5123/sw")!, verifier: v, state: "s1")
        let q = URLComponents(url: u, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(u.host() == "sim.logonvalidation.net" && u.path == "/authorize")
        #expect(q.first { $0.name == "code_challenge" }?.value == SaxoAuth.challenge(v))
        #expect(q.first { $0.name == "redirect_uri" }?.value == "http://localhost:5123/sw")
    }

    func saxo(_ fake: SaxoFake, secrets: MemorySecretStore = MemorySecretStore(), live: Bool = false) -> SaxoBroker {
        let c = BrokerConfiguration(id: "sx", kind: BrokerRegistry.saxo, name: "Saxo")
        secrets.set("devtoken", account: c.secretAccount("token"))
        let ctx = BrokerContext(secrets: secrets, fetch: { await fake.answer($0) }, now: { Date(timeIntervalSince1970: 1_796_299_200) })
        var values = ["appKey": "app1"]
        if live { values["environment"] = "live" }
        return SaxoBroker(config: c, settings: ProviderSettings(values: values.merging(["token": "devtoken"]) { a, _ in a }), context: ctx)
    }

    @Test func saxoPlacesAndFollowsAnOrder() async throws {
        let fake = SaxoFake()
        await fake.set("/port/v1/users/me", #"{"ClientKey":"CK1","Name":"Test"}"#)
        await fake.set("/port/v1/accounts/me", #"{"Data":[{"AccountKey":"AK1","AccountId":"123","Currency":"EUR","Active":true}]}"#)
        await fake.set("/port/v1/balances", #"{"CashBalance":100000,"CashAvailableForTrading":99000}"#)
        await fake.set("/ref/v1/instruments", #"{"Data":[{"Identifier":111,"AssetType":"Etf","Symbol":"VWCE:xlon","Description":"All-World USD","ExchangeId":"LSE","CurrencyCode":"USD"},{"Identifier":222,"AssetType":"Etf","Symbol":"VWCE:xetr","Description":"All-World","ExchangeId":"XETR","CurrencyCode":"EUR"}]}"#)
        await fake.set("/trade/v2/orders", #"{"OrderId":"5001"}"#)
        let b = saxo(fake)
        let accounts = try await b.accounts()
        #expect(accounts == [BrokerAccount(id: "AK1", name: "123", currency: "EUR", cash: 99000)])
        let found = try await b.find(inst, isin: "IE00BK5BQT80")
        #expect(found.map(\.ref) == ["222:Etf", "111:Etf"])   // the euro listing first
        let sent = await fake.sent
        #expect(sent.contains { $0.url!.query?.contains("Keywords=IE00BK5BQT80") == true })
        #expect(sent.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer devtoken" })
        #expect(sent.allSatisfy { $0.url!.absoluteString.hasPrefix("https://gateway.saxobank.com/sim/openapi/") })

        let r = request(type: .limit, limit: 112.5, ref: "222:Etf")
        let u = try await b.place(r, reference: "R1")
        #expect(u.status == .working && u.brokerOrderID == "5001")
        let body = try #require(await fake.body("/trade/v2/orders"))
        #expect(body["Uic"] as? Int == 222 && body["AssetType"] as? String == "Etf" && body["BuySell"] as? String == "Buy")
        #expect(body["Amount"] as? Double == 10 && body["OrderType"] as? String == "Limit" && body["OrderPrice"] as? Double == 112.5)
        #expect(body["ManualOrder"] as? Bool == true && body["AccountKey"] as? String == "AK1")
        #expect((body["OrderDuration"] as? [String: String])?["DurationType"] == "DayOrder")
        #expect(body["ExternalReference"] as? String == "R1")
        #expect(await fake.sent.last?.value(forHTTPHeaderField: "x-request-id") == "R1")

        var o = BrokerOrder(brokerID: "sx", brokerName: "Saxo", practice: true, request: r, status: .working)
        OrderBook.apply(u, to: &o, at: .now)
        await fake.set("/cs/v1/audit/orderactivities", #"{"Data":[{"LogId":1,"Status":"Placed","OrderId":"5001"},{"LogId":2,"Status":"FinalFill","FilledAmount":10,"AveragePrice":112.4,"OrderId":"5001"}]}"#)
        let fills = OrderBook.apply(try await b.update(o), to: &o, at: .now)
        #expect(o.status == .filled && fills.count == 1 && fills[0].price == 112.4 && fills[0].fees == 2)

        await fake.set("/trade/v2/orders/5001", "")
        #expect(try await b.cancel(o) == nil)   // Saxo confirms later
        let del = try #require(await fake.sent.last)
        #expect(del.httpMethod == "DELETE" && del.url!.query == "AccountKey=AK1")
    }

    @Test func saxoFollowsAnOrderWithoutItsHistory() async throws {
        // No order history (404, as parts of reporting are missing on SIM): the open orders, then the positions.
        let fake = SaxoFake()
        await fake.set("/port/v1/users/me", #"{"ClientKey":"CK1"}"#)
        await fake.set("/port/v1/orders/me", #"{"Data":[{"OrderId":"77"}]}"#)
        let b = saxo(fake)
        let o = BrokerOrder(brokerID: "sx", brokerName: "Saxo", practice: true, request: request(ref: "222:Etf"), brokerOrderID: "77", status: .working)
        #expect(try await b.update(o).status == .working)
        await fake.set("/port/v1/orders/me", #"{"Data":[]}"#)
        await fake.set("/port/v1/positions/me", #"{"Data":[{"PositionBase":{"SourceOrderId":"77","Amount":10,"OpenPrice":112.3}}]}"#)
        let u = try await b.update(o)
        #expect(u.status == .filled && u.filledQuantity == 10 && u.averagePrice == 112.3)
        await fake.set("/port/v1/positions/me", #"{"Data":[]}"#)
        let gone = try await b.update(o)
        #expect(gone.status == .unknown && gone.message?.contains("record the execution") == true)
    }

    @Test func fillsNeverExceedTheOrderAndNeedAPrice() {
        var o = BrokerOrder(brokerID: "x", brokerName: "X", practice: false, request: request(qty: 10), status: .working)
        // A broker reporting more than was ordered books the order's quantity only.
        OrderBook.apply(OrderUpdate(status: .filled, filledQuantity: 25, averagePrice: 100), to: &o, at: .now)
        #expect(o.filledQuantity == 10 && o.status == .filled)
        // "Filled" without a price: the order stays open (unknown) to be recorded by hand.
        var p = BrokerOrder(brokerID: "x", brokerName: "X", practice: false, request: request(qty: 10), status: .working)
        let added = OrderBook.apply(OrderUpdate(status: .filled, filledQuantity: 10), to: &p, at: .now)
        #expect(added.isEmpty && p.status == .unknown && p.status.isOpen && p.message?.contains("record the execution") == true)
        let stamped = p.updated
        OrderBook.apply(OrderUpdate(status: .filled, filledQuantity: 10), to: &p, at: .now.addingTimeInterval(60))
        #expect(p.updated == stamped)   // nothing changed: the time stays, so a stuck order ages out
        OrderBook.record(OrderFill(date: .now, quantity: 10, price: 101, fees: 0), in: &p)
        #expect(p.status == .filled)
        // A final state that covers what was filled (part of the order) is closed as filled.
        var q = BrokerOrder(brokerID: "x", brokerName: "X", practice: false, request: request(qty: 10), status: .working)
        OrderBook.apply(OrderUpdate(status: .cancelled, filledQuantity: 4, averagePrice: 100), to: &q, at: .now)
        #expect(q.status == .cancelled && q.filledQuantity == 4)
    }

    @Test func savedOrdersReadOneByOne() throws {
        let good = BrokerOrder(brokerID: "sim", brokerName: "P", practice: true, request: request(), status: .working,
                               created: Date(timeIntervalSince1970: 1_796_299_200), book: true)
        var json = String(decoding: try JSONEncoder.app.encode([good]), as: UTF8.self)
        #expect(json.contains("\"status\" : \"working\""))
        // A second entry this version can't read (no request) and one with a status it doesn't know.
        json = String(json.dropLast()) + #", {"id":"0D3B1F2A-1111-4222-8333-944455556666","brokerID":"x"}, "#
            + String(String(decoding: try JSONEncoder.app.encode(good), as: UTF8.self)).replacingOccurrences(of: "\"working\"", with: "\"someday\"")
                .replacingOccurrences(of: good.id.uuidString, with: "0D3B1F2A-1111-4222-8333-944455556667") + "]"
        let file = #"{"providers":[],"activeProviderID":"demo","watchlists":[],"brokerOrders":"# + json + "}"
        let d = try JSONDecoder.app.decode(AppData.self, from: Data(file.utf8))
        #expect(d.brokerOrders.count == 2 && d.brokerOrders[0] == good && d.brokerOrders[1].status == .unknown)
        // A file from before brokers.
        let old = try JSONDecoder.app.decode(AppData.self, from: Data(#"{"providers":[],"activeProviderID":"demo","watchlists":[]}"#.utf8))
        #expect(old.brokers.isEmpty && old.brokerOrders.isEmpty && old.activeBrokerID == nil)
    }

    @Test func saxoReadsTheWholeHistoryAndFindsALostOrder() async throws {
        let fake = SaxoFake()
        await fake.set("/port/v1/users/me", #"{"ClientKey":"CK1"}"#)
        // Partly filled, then cancelled before the next look: the fill still counts.
        await fake.set("/cs/v1/audit/orderactivities", #"{"Data":[{"LogId":1,"Status":"Placed"},{"LogId":2,"Status":"Fill","FilledAmount":4,"AveragePrice":110},{"LogId":3,"Status":"Cancelled"}]}"#)
        let b = saxo(fake)
        var o = BrokerOrder(brokerID: "sx", brokerName: "Saxo", practice: true, request: request(ref: "222:Etf"), brokerOrderID: "9", status: .working)
        let u = try await b.update(o)
        #expect(await fake.sent.last { $0.url!.path.hasSuffix("orderactivities") }?.url?.query?.contains("EntryType=All") == true)
        OrderBook.apply(u, to: &o, at: .now)
        #expect(o.status == .cancelled && o.filledQuantity == 4 && o.averagePrice == 110)
        // The answer to the order was lost: found among the open orders by the app's reference.
        let lost = BrokerOrder(brokerID: "sx", brokerName: "Saxo", practice: true, request: request(ref: "222:Etf"), status: .unknown)
        await fake.set("/port/v1/orders/me", #"{"Data":[{"OrderId":"31","ExternalReference":"\#(lost.id.uuidString)"}]}"#)
        let found = try await b.update(lost)
        #expect(found.status == .working && found.brokerOrderID == "31")
        await fake.set("/port/v1/orders/me", #"{"Data":[]}"#)
        #expect(try await b.update(lost).status == .unknown)
    }

    @Test func saxoSimAndLiveSessionsAreApartAndRefreshOnce() async throws {
        let fake = SaxoFake()
        let secrets = MemorySecretStore()
        let past = Date(timeIntervalSince1970: 1_796_299_200 - 3_600)
        let stale = SaxoSession(accessToken: "OLD", accessExpires: past, refreshToken: "RT1",
                                refreshExpires: Date(timeIntervalSince1970: 1_796_299_200 + 3_600), verifier: "v")
        SaxoBroker.write(stale, secrets, "broker.sx.session")
        await fake.set("/token", #"{"access_token":"NEW","expires_in":1200,"refresh_token":"RT2","refresh_token_expires_in":2400}"#)
        await fake.set("/port/v1/users/me", #"{"ClientKey":"CK1"}"#)
        let sim = saxo(fake, secrets: secrets), sim2 = saxo(fake, secrets: secrets)
        async let a = sim.testConnection()
        async let c = sim2.testConnection()
        _ = try await (a, c)
        let tokens = await fake.sent.filter { $0.url!.path == "/token" }
        #expect(tokens.count == 1 && String(decoding: tokens[0].httpBody ?? Data(), as: UTF8.self).contains("refresh_token=RT1"))
        #expect(await fake.sent.filter { $0.url!.path.hasSuffix("users/me") }.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer NEW" })
        // LIVE doesn't see the SIM session.
        #expect(await !saxo(fake, secrets: secrets, live: true).isSignedIn())
    }

    @Test func loopbackRedirectCatchesTheBrowsersAnswer() async throws {
        let r = try LoopbackRedirect(path: "/sharewatching")
        defer { r.stop() }
        let url = try await r.start()
        #expect(url.host() == "localhost" && url.path == "/sharewatching" && (url.port ?? 0) > 0)
        let other = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(url.port!)/favicon.ico")!)
        #expect((other.1 as? HTTPURLResponse)?.statusCode == 404)
        async let reply = r.wait(seconds: 10)
        let page = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(url.port!)/sharewatching?code=C1&state=S1")!)
        #expect((page.1 as? HTTPURLResponse)?.statusCode == 200)
        #expect(try await reply == ["code": "C1", "state": "S1"])
    }

    @Test func saxoRefusalsAndSignIn() async throws {
        let fake = SaxoFake()
        await fake.set("/port/v1/accounts/me", #"{"Data":[{"AccountKey":"AK1","Currency":"EUR"}]}"#)
        await fake.set("/trade/v2/orders/precheck", #"{"ErrorInfo":{"ErrorCode":"TooFarFromMarket","Message":"Price is too far from the market"}}"#, status: 400)
        await fake.set("/trade/v2/orders", #"{"ErrorInfo":{"ErrorCode":"InsufficientCash","Message":"Not enough cash"}}"#, status: 400)
        let b = saxo(fake)
        let c = try await b.check(request(ref: "222:Etf"))
        #expect(!c.ok && c.messages == ["Price is too far from the market"])
        await #expect(throws: BrokerError.rejected("Not enough cash")) { try await b.place(request(ref: "222:Etf"), reference: "R1") }
        await #expect(throws: BrokerError.self) { try await b.place(request(ref: "not-a-saxo-ref"), reference: "R1") }

        // LIVE never uses the developer token: it needs a sign-in.
        let live = saxo(fake, live: true)
        await #expect(throws: BrokerError.notSignedIn("Saxo")) { try await live.accounts() }
        #expect(await !live.isSignedIn())

        // Sign-in: the code is exchanged at the LIVE token endpoint, and the session kept in the Keychain.
        let secrets = MemorySecretStore()
        let s = saxo(fake, secrets: secrets, live: true)
        await fake.set("/token", #"{"access_token":"AT","expires_in":1200,"token_type":"Bearer","refresh_token":"RT","refresh_token_expires_in":2400}"#)
        await fake.set("/port/v1/users/me", #"{"ClientKey":"CK1"}"#)
        let redirect = URL(string: "http://localhost:5555/sharewatching")!
        let (url, verifier) = try s.signInRequest(redirect: redirect, state: "st")
        #expect(url.host() == "live.logonvalidation.net")
        _ = try await s.completeSignIn(code: "CODE", verifier: verifier, redirect: redirect)
        let tokenReq = try #require(await fake.sent.first { $0.url!.path == "/token" })
        let form = String(decoding: tokenReq.httpBody ?? Data(), as: UTF8.self)
        #expect(tokenReq.url!.host() == "live.logonvalidation.net" && form.contains("grant_type=authorization_code")
                && form.contains("code=CODE") && form.contains("code_verifier=\(verifier)") && !form.contains("client_secret"))
        #expect(secrets.get(account: "broker.sx.session.live")?.contains("RT") == true)
        #expect(await fake.sent.last?.value(forHTTPHeaderField: "Authorization") == "Bearer AT")
        #expect(await s.isSignedIn())
        await s.signOut()
        #expect(secrets.get(account: "broker.sx.session.live") == nil)
    }
}

@Suite struct SaxoRedirectTests {
    @Test func onlyAnHTTPLocalhostRedirectIsKept() {
        #expect(SaxoBroker.redirect(nil).absoluteString == "http://localhost/sharewatching")
        #expect(SaxoBroker.redirect("").absoluteString == "http://localhost/sharewatching")
        #expect(SaxoBroker.redirect("https://www.example.com").absoluteString == "http://localhost/sharewatching")
        #expect(SaxoBroker.redirect("https://localhost/x").absoluteString == "http://localhost/sharewatching")
        #expect(SaxoBroker.redirect("http://localhost/mine").path == "/mine")
        #expect(SaxoBroker.redirect(" http://127.0.0.1/cb ").path == "/cb")
    }
}
