// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct SaxoPriceTests {
    func provider(_ fake: SaxoFake) -> SaxoPriceProvider {
        let c = BrokerConfiguration(id: "sx", kind: BrokerRegistry.saxo, name: "Saxo Bank SIM")
        let ctx = BrokerContext(secrets: MemorySecretStore(), fetch: { await fake.answer($0) }, now: { Date(timeIntervalSince1970: 1_796_299_200) })
        let b = SaxoBroker(config: c, settings: ProviderSettings(values: ["appKey": "app1", "token": "devtoken"]), context: ctx)
        return SaxoPriceProvider(id: "saxo-p", name: "Saxo prices", broker: b)
    }
    static let search = #"{"Data":[{"Identifier":111,"AssetType":"Etf","Symbol":"VWCE:xlon","Description":"All-World USD","ExchangeId":"LSE_ETF","CurrencyCode":"USD","SummaryType":"Instrument"},{"Identifier":222,"AssetType":"Etf","Symbol":"VWCE:xetr","Description":"All-World","ExchangeId":"XETR","CurrencyCode":"EUR","SummaryType":"Instrument"}]}"#

    @Test func keys() {
        #expect(SaxoPriceProvider.SaxoKey.parse("222:Etf") == .init(uic: "222", assetType: "Etf"))
        #expect(SaxoPriceProvider.SaxoKey.parse("VWCE:xetr") == nil)
        #expect(SaxoPriceProvider.SaxoKey.parse("222") == nil)
    }

    @Test func searchAndRank() async throws {
        let fake = SaxoFake()
        await fake.set("/ref/v1/instruments", Self.search)
        let p = provider(fake)
        let found = try await p.search("VWCE")
        #expect(found.map(\.symbol) == ["VWCE:xlon", "VWCE:xetr"] && found[1].currency == "EUR" && found[1].providerID == "saxo-p")
        // A fund from EODHD: the Xetra listing in euros comes first.
        let eodhd = Instrument(symbol: "VWCE.XETRA", name: "Vanguard FTSE All-World", currency: "EUR", providerID: "eod")
        let m = try await p.matches(for: eodhd, isin: "IE00BK5BQT80")
        #expect(m.first?.1 == .init(uic: "222", assetType: "Etf"))
        let q = await fake.sent.last!.url!.query ?? ""
        #expect(q.contains("Keywords=IE00BK5BQT80"))
        #expect(await fake.sent.last!.value(forHTTPHeaderField: "Authorization") == "Bearer devtoken")
    }

    @Test func quotesWithBidAndAsk() async throws {
        let fake = SaxoFake()
        await fake.set("/trade/v1/infoprices/list", #"{"Data":[{"Uic":222,"AssetType":"Etf","LastUpdated":"2026-12-07T14:01:02.123Z","Quote":{"Bid":131.9,"Ask":132.02,"Mid":131.96,"DelayedByMinutes":15},"PriceInfoDetails":{"LastTraded":131.98,"LastClose":130.5}}]}"#)
        let p = provider(fake)
        let qs = try await p.quotes(for: ["222:Etf"])
        let q = try #require(qs.first)
        #expect(q.symbol == "222:Etf" && q.price == 131.98 && q.previousClose == 130.5 && q.delayed && q.bid == 131.9 && q.ask == 132.02)
        #expect(abs(q.time.timeIntervalSince1970 - 1_796_652_062.123) < 0.01)
        let url = await fake.sent.last!.url!
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(items.contains(URLQueryItem(name: "Uics", value: "222")) && items.contains(URLQueryItem(name: "AssetType", value: "Etf")))
        #expect(url.absoluteString.hasPrefix("https://gateway.saxobank.com/sim/openapi/trade/v1/infoprices/list"))
    }

    @Test func quoteFallsBackToMidThenClose() {
        let j: [String: Any] = ["Data": [["Uic": 1, "AssetType": "Etf", "Quote": ["Bid": 9.0, "Ask": 11.0]],
                                         ["Uic": 2, "AssetType": "Etf", "Quote": [String: Any](), "PriceInfoDetails": ["LastClose": 5.0]],
                                         ["Uic": 3, "AssetType": "Etf", "Quote": ["Bid": 0]]]]
        let q = SaxoPriceProvider.parseQuotes(j)
        #expect(q.map(\.1.price) == [10, 5])
    }

    @Test func barsPageBackwards() async throws {
        let fake = SaxoFake()
        await fake.set("/chart/v3/charts", #"{"Data":[{"Time":"2026-12-03T00:00:00Z","Open":10,"High":12,"Low":9,"Close":11,"Volume":100},{"Time":"2026-12-04T00:00:00Z","Open":11,"High":13,"Low":10,"Close":12}]}"#)
        let p = provider(fake)
        let end = Date(timeIntervalSince1970: 1_796_947_200)   // 2026-12-07
        let bars = try await p.bars(for: "222:Etf", interval: .d1, range: DateInterval(start: end.addingTimeInterval(-30 * 86_400), end: end))
        #expect(bars.map(\.close) == [11, 12] && bars[0].high == 12 && bars[1].volume == nil)
        let items = URLComponents(url: await fake.sent.last!.url!, resolvingAgainstBaseURL: false)!.queryItems!
        #expect(items.contains(URLQueryItem(name: "Horizon", value: "1440")) && items.contains(URLQueryItem(name: "Mode", value: "UpTo")))
        #expect(await fake.sent.count == 1)                     // fewer than 1200: no older page
    }

    @Test func fxBarsUseTheMiddle() {
        let b = SaxoPriceProvider.parseBars(["Data": [["Time": "2026-12-03T00:00:00Z", "OpenBid": 1.0, "OpenAsk": 1.2, "CloseBid": 2.0, "CloseAsk": 2.2,
                                                       "HighBid": 3.0, "HighAsk": 3.2, "LowBid": 0.5, "LowAsk": 0.7]]])
        #expect(b.first.map { abs($0.close - 2.1) < 1e-9 && abs($0.open - 1.1) < 1e-9 && abs($0.high - 3.1) < 1e-9 } == true)
    }

    @Test func notSignedInSaysWhereToSignIn() async {
        let fake = SaxoFake()
        await fake.set("/trade/v1/infoprices/list", "{}", status: 401)
        do {
            _ = try await provider(fake).quotes(for: ["222:Etf"])
            Issue.record("expected an error")
        } catch {
            #expect(error.localizedDescription.contains("Settings → Brokers"))
        }
    }

    @Test func exchanges() {
        #expect(SaxoPriceProvider.sameExchange("XETR", "XETRA") && SaxoPriceProvider.sameExchange("PAR", "PA"))
        #expect(!SaxoPriceProvider.sameExchange("XETR", "PA"))
    }
}
