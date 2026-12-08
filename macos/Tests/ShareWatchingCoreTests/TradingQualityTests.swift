// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct TradingQualityTests {
    let t0 = Date(timeIntervalSince1970: 1_796_299_200)   // 2026-12-03 12:00 GMT
    var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    func q(_ bid: Double, _ ask: Double, at t: Date) -> Quote { Quote(symbol: "X", price: (bid + ask) / 2, time: t, bid: bid, ask: ask) }

    @Test func logKeepsOneSampleInAQuarterHour() {
        var log = SpreadLog()
        do { let r = log.record("a", q(99.9, 100.1, at: t0)); #expect(r) }
        do { let r = log.record("a", q(99.9, 100.1, at: t0.addingTimeInterval(600))); #expect(!r) }   // too soon
        do { let r = log.record("a", q(99.9, 100.1, at: t0)); #expect(!r) }                           // the same quote again
        do { let r = log.record("a", q(99.8, 100.2, at: t0.addingTimeInterval(900))); #expect(r) }
        do { let r = log.record("a", Quote(symbol: "X", price: 100, time: t0.addingTimeInterval(1800))); #expect(!r) }   // no bid and ask
        do { let r = log.record("a", q(50, 100, at: t0.addingTimeInterval(2700))); #expect(!r) }                        // a shut market's quote
        #expect(log.samples["a"]!.count == 2)
        #expect(abs(log.samples["a"]![0].spread - 0.2) < 1e-9)
        // Older than 90 days goes.
        do { let r = log.record("a", q(99.9, 100.1, at: t0.addingTimeInterval(91 * 86_400))); #expect(r) }
        #expect(log.samples["a"]!.count == 1)
    }

    @Test func logIsSavedAndLoaded() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var log = SpreadLog()
        log.record("a", q(99.9, 100.1, at: t0))
        log.save(to: dir)
        #expect(SpreadLog.load(from: dir) == log)
        #expect(SpreadLog.load(from: dir.appendingPathComponent("none")) == SpreadLog())
    }

    @Test func profileByHour() throws {
        var samples: [SpreadSample] = []
        for day in 0..<3 {
            for i in 0..<8 {
                let t = t0.addingTimeInterval(Double(day) * 86_400 + Double(i - 4) * 3_600)   // 08:00–15:00
                samples.append(SpreadSample(time: t, spread: i == 0 ? 0.4 : 0.1))
            }
        }
        let p = try #require(SpreadProfile.make(samples, calendar: utc))
        #expect(p.count == 24 && p.days == 3 && p.enough)
        #expect(abs(p.median - 0.1) < 1e-9)
        #expect(p.widest?.hour == 8 && abs(p.widest!.median - 0.4) < 1e-9)
        #expect(p.hours.count == 8)
        #expect(p.isWide(0.2) && !p.isWide(0.11))
        // Too little to say.
        #expect(!SpreadProfile.make(Array(samples.prefix(8)), calendar: utc)!.enough)
        #expect(SpreadProfile.make([]) == nil)
    }

    func listing(_ sym: String, _ ccy: String, _ bid: Double, _ ask: Double, volume: Double? = nil, primary: Bool = false, current: Bool = false) -> ListingQuality {
        ListingQuality(instrument: Instrument(symbol: sym, exchange: sym.uppercased(), currency: ccy, providerID: "sx"), key: sym,
                       quote: q(bid, ask, at: t0), averageVolume: volume, primary: primary, current: current)
    }

    @Test func bestListing() {
        let a = listing("a", "EUR", 99.9, 100.1, volume: 10, current: true)   // 0.20%
        let b = listing("b", "EUR", 99.95, 100.05, volume: 5)                   // 0.10%
        let c = listing("c", "USD", 99.955, 100.045, volume: 50)                // 0.09%: within 0.01, more volume
        #expect(TradingQuality.best([a, b, c])?.key == "c")
        #expect(TradingQuality.best([a, b, listing("d", "EUR", 99.955, 100.045, current: true)])?.key == "d")   // the current one wins a tie
        #expect(TradingQuality.best([]) == nil)
        #expect(TradingQuality.best([ListingQuality(instrument: a.instrument, key: "x")]) == nil)
    }

    @Test func averageVolumeOverTwentyDays() throws {
        let bars = (0..<30).map { Bar(time: t0.addingTimeInterval(Double($0) * 86_400), open: 10, high: 10, low: 10, close: 10, volume: $0 < 10 ? 1_000 : 100) }
        let v = try #require(TradingQuality.averageVolume(bars))
        #expect(v.volume == 100 && v.turnover == 1_000)
        #expect(TradingQuality.averageVolume([Bar(time: t0, open: 1, high: 1, low: 1, close: 1)]) == nil)
    }

    @Test func usualOrderSize() {
        let vwce = Instrument(symbol: "VWCE.XETRA", currency: "EUR", providerID: "p")
        let iwda = Instrument(symbol: "IWDA.AS", currency: "EUR", providerID: "p")
        let spy = Instrument(symbol: "SPY.US", currency: "USD", providerID: "p")
        let txs = [Trade(date: t0, kind: .buy, instrument: vwce, quantity: 10, price: 100),
                   Trade(date: t0, kind: .buy, instrument: vwce, quantity: 30, price: 100),
                   Trade(date: t0, kind: .dividend, instrument: vwce, quantity: 1, price: 50_000),
                   Trade(date: t0, kind: .buy, instrument: iwda, quantity: 5, price: 100)]
        #expect(TradingQuality.usualOrder(vwce, transactions: txs) { _, _, _ in nil } == 2_000)
        // None of its own: across all, converted.
        #expect(TradingQuality.usualOrder(spy, transactions: txs) { a, _, _ in a * 1.1 } == 1_100)
        #expect(TradingQuality.usualOrder(spy, transactions: []) { _, _, _ in nil } == nil)
    }

    @Test func warnings() throws {
        var samples: [SpreadSample] = []
        for i in 0..<40 { samples.append(SpreadSample(time: t0.addingTimeInterval(Double(i) * 3_600 * 3), spread: 0.1)) }
        let profile = SpreadProfile.make(samples, calendar: utc)
        let check = ListingCheck(listings: [listing("here", "EUR", 99.85, 100.15, current: true),          // 0.30%
                                            listing("cheap", "USD", 99.95, 100.05, primary: true)],         // 0.10%
                                 checked: t0, isin: "IE00BK5BQT80")
        let w = TradingQuality.warnings(spread: 0.3, profile: profile, check: check, amount: 10_000, currency: "EUR")
        #expect(w.count == 2)
        let pct = TradingQuality.pct, money = TradingQuality.money
        #expect(w[0].contains("\(pct(0.3)) now") && w[0].contains("\(pct(0.1)) usually"))
        #expect(w[1].contains("cheap") && w[1].contains("about \(money(10, "EUR")) less on \(money(10_000, "EUR"))") && w[1].contains("trades in USD"))
        // Usual spread and the cheapest listing already: nothing to say.
        #expect(TradingQuality.warnings(spread: 0.1, profile: profile, check: nil, amount: 1_000, currency: "EUR").isEmpty)
        let same = ListingCheck(listings: [listing("here", "EUR", 99.95, 100.05, current: true)], checked: t0, isin: nil)
        #expect(TradingQuality.warnings(spread: nil, profile: nil, check: same, amount: nil, currency: "EUR").isEmpty)
    }

    @Test func listingsFromSaxoSearch() {
        let rows: [[String: Any]] = [
            ["Identifier": 111, "AssetType": "Etf", "Symbol": "VWCE:xlon", "Description": "Vanguard FTSE All-World", "ExchangeId": "LSE_ETF", "CurrencyCode": "USD", "PrimaryListing": 222],
            ["Identifier": 222, "AssetType": "Etf", "Symbol": "VWCE:xetr", "Description": "Vanguard FTSE All-World", "ExchangeId": "XETR", "CurrencyCode": "EUR", "PrimaryListing": 222],
            ["Identifier": 333, "AssetType": "Etf", "Symbol": "VWCEX:xmil", "Description": "Another fund", "ExchangeId": "MIL_ETF", "CurrencyCode": "EUR"],
            ["Identifier": 444, "AssetType": "Fund", "Symbol": "VWCEF", "Description": "Vanguard FTSE All-World", "ExchangeId": "", "CurrencyCode": "EUR"]]
        let eod = Instrument(symbol: "VWCE.XETRA", name: "Vanguard FTSE All-World", exchange: "XETRA", currency: "EUR", providerID: "eod")
        // By ISIN: every exchange listing Saxo answers (not its mutual fund).
        let byISIN = SaxoPriceProvider.listings(rows, of: eod, byISIN: true, providerID: "sx")
        #expect(byISIN.map(\.key.uic) == ["111", "222", "333"])
        #expect(byISIN.map(\.primary) == [false, true, false])
        // By code: only the best match's own listings.
        let byCode = SaxoPriceProvider.listings(rows, of: eod, byISIN: false, providerID: "sx")
        #expect(Set(byCode.map(\.key.uic)) == ["111", "222"])
        // The current one: by Saxo key, else on its exchange in its currency.
        #expect(TradingQuality.currentIndex(byISIN, of: eod, saxoKey: .init(uic: "111", assetType: "Etf")) == 0)
        #expect(TradingQuality.currentIndex(byISIN, of: eod, saxoKey: nil) == 1)
        let elsewhere = Instrument(symbol: "VWCE.PA", currency: "EUR", providerID: "eod")
        #expect(TradingQuality.currentIndex(byISIN, of: elsewhere, saxoKey: nil) == nil)
    }
}

@MainActor final class QualityHostFake: TradingQualityHost {
    var data = AppData.initial
    var quotes: [String: Quote] = [:]
    var built: [String: any MarketDataProvider] = [:]
    func latestQuote(_ id: String) -> Quote? { quotes[id] }
    func convert(_ amount: Double, from: String, to: String, on date: Date?) -> Double? { from == "USD" && to == "EUR" ? amount * 0.9 : nil }
    func priceSource(_ inst: Instrument) -> (providerID: String, symbol: String) {
        data.priceRoutes[inst.id].map { ($0.providerID, $0.symbol) } ?? (inst.providerID, inst.symbol)
    }
    func provider(_ configID: String) throws -> any MarketDataProvider {
        guard let p = built[configID] else { throw ProviderError.notConfigured(configID) }
        return p
    }
    func isinForListings(_ inst: Instrument) async -> String? { "IE00BK5BQT80" }
}

@Suite @MainActor struct TradingQualityDeskTests {
    let inst = Instrument(symbol: "VWCE.XETRA", name: "Vanguard FTSE All-World", exchange: "XETRA", currency: "EUR", providerID: "eod")

    @Test func checksListingsThroughSaxo() async throws {
        let fake = SaxoFake()
        await fake.set("/ref/v1/instruments", #"{"Data":[{"Identifier":111,"AssetType":"Etf","Symbol":"VWCE:xlon","Description":"Vanguard FTSE All-World","ExchangeId":"LSE_ETF","CurrencyCode":"USD","PrimaryListing":222},{"Identifier":222,"AssetType":"Etf","Symbol":"VWCE:xetr","Description":"Vanguard FTSE All-World","ExchangeId":"XETR","CurrencyCode":"EUR","PrimaryListing":222}]}"#)
        await fake.set("/trade/v1/infoprices/list", #"{"Data":[{"Uic":111,"AssetType":"Etf","Quote":{"Bid":99.9,"Ask":100.1}},{"Uic":222,"AssetType":"Etf","Quote":{"Bid":99.95,"Ask":100.05}}]}"#)
        await fake.set("/chart/v3/charts", #"{"Data":[{"Time":"2026-12-02T00:00:00Z","Open":100,"High":100,"Low":100,"Close":100,"Volume":5000}]}"#)
        let host = QualityHostFake()
        host.data.providers.append(ProviderConfiguration(id: "sx", kind: ProviderRegistry.saxoPrices, name: "Saxo"))
        host.built["sx"] = SaxoPriceTests().provider(fake)
        let desk = TradingQualityDesk(host: host, folder: nil)
        await desk.checkListings(inst)
        let c = try #require(desk.checks[inst.id])
        #expect(desk.checkErrors[inst.id] == nil)
        #expect(c.listings.map(\.key) == ["222:Etf", "111:Etf"])     // the current (Xetra, primary) first
        #expect(c.current?.key == "222:Etf" && c.best?.key == "222:Etf")
        #expect(c.listings[0].averageVolume == 5000 && c.listings[0].averageTurnover == 500_000)
        #expect(abs(c.listings[1].spread! - 0.2) < 1e-9)
        #expect((await fake.sent.first!.url!.query ?? "").contains("Keywords=IE00BK5BQT80"))
    }

    @Test func withoutSaxoItSaysWhatIsNeeded() async {
        let host = QualityHostFake()
        let desk = TradingQualityDesk(host: host, folder: nil)
        #expect(!desk.canCheckListings())
        await desk.checkListings(inst)
        #expect(desk.checkErrors[inst.id]?.contains("Saxo Bank (prices)") == true)
    }

    @Test func navPremiumAgainstThatDaysClose() async throws {
        let host = QualityHostFake()
        let navDay = Date(timeIntervalSince1970: 1_796_299_200)   // 3 Dec 12:00 GMT
        host.data.providers.append(ProviderConfiguration(id: "nav", kind: ProviderRegistry.demo, name: "NAV"))
        host.built["nav"] = FixedQuotes(Quote(symbol: "NAV1", price: 110, time: navDay))
        let desk = TradingQualityDesk(host: host, folder: nil)
        desk.setNAVSource(inst, NAVSource(providerID: "nav", symbol: "NAV1", currency: "USD"))
        let bars = [Bar(time: navDay.addingTimeInterval(-86_400), open: 1, high: 1, low: 1, close: 98, volume: nil),
                    Bar(time: Calendar.current.startOfDay(for: navDay), open: 1, high: 1, low: 1, close: 99.99, volume: nil)]
        await desk.readNAV(inst, bars: bars)
        let r = try #require(desk.navReadings[inst.id])
        #expect(abs(r.nav - 99) < 1e-9 && r.price == 99.99 && r.sameDay)
        #expect(abs(r.premium - 1) < 1e-6)
        // No rate for the NAV's currency: said, no reading.
        desk.setNAVSource(inst, NAVSource(providerID: "nav", symbol: "NAV1", currency: "GBP"))
        await desk.readNAV(inst, bars: bars)
        #expect(desk.navReadings[inst.id] == nil && desk.navErrors[inst.id]?.contains("GBP") == true)
        desk.setNAVSource(inst, nil)
        #expect(host.data.navSources[inst.id] == nil)
    }

    @Test func recordsSpreadsAndWarnsOnTheOrderScreen() {
        let host = QualityHostFake()
        let desk = TradingQualityDesk(host: host, folder: nil)
        let t0 = Date(timeIntervalSince1970: 1_796_299_200)
        for i in 0..<30 { desk.record(inst.id, Quote(symbol: "X", price: 100, time: t0.addingTimeInterval(Double(i) * 7_200), bid: 99.95, ask: 100.05)) }
        #expect(desk.profile(inst.id)?.count == 30)
        host.quotes[inst.id] = Quote(symbol: "X", price: 100, bid: 99.8, ask: 100.2)
        #expect(desk.warnings(inst, amount: 1_000).first?.contains(TradingQuality.pct(0.4) + " now") == true)
    }
}

/// A provider that answers one quote.
actor FixedQuotes: MarketDataProvider {
    nonisolated let id = "fixed"
    nonisolated let displayName = "Fixed"
    let quote: Quote
    init(_ q: Quote) { quote = q }
    nonisolated var capabilities: ProviderCapabilities { ProviderCapabilities(intervals: [.d1], search: false, quotes: true) }
    func search(_ query: String) async throws -> [Instrument] { [] }
    func quotes(for symbols: [String]) async throws -> [Quote] { [quote] }
    func bars(for symbol: String, interval: BarInterval, range: DateInterval) async throws -> [Bar] { [] }
    func testConnection() async throws -> String { "" }
}
