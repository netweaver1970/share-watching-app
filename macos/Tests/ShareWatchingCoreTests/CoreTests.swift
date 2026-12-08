// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

func bar(_ t: Double, _ o: Double, _ h: Double, _ l: Double, _ c: Double, _ v: Double? = 1) -> Bar {
    Bar(time: Date(timeIntervalSince1970: t), open: o, high: h, low: l, close: c, volume: v)
}

/// A fetcher that answers from a URL → JSON table and records the requests.
final class FakeHTTP: @unchecked Sendable {
    var answers: [(contains: String, status: Int, body: String)] = []
    var requests: [URLRequest] = []
    var fetcher: HTTPFetcher {
        { req in
            self.requests.append(req)
            let u = req.url!.absoluteString
            guard let a = self.answers.first(where: { u.contains($0.contains) }) else { return (Data("not found".utf8), 404) }
            return (Data(a.body.utf8), a.status)
        }
    }
}

@Suite struct IndicatorTests {
    @Test func sma() {
        let r = Indicators.sma([1, 2, 3, 4, 5], 3)
        #expect(r[0] == nil && r[1] == nil)
        #expect(r[2] == 2 && r[3] == 3 && r[4] == 4)
    }

    @Test func emaSeededWithSMA() {
        let r = Indicators.ema([1, 2, 3, 4], 3)
        #expect(r[2] == 2)
        #expect(abs(r[3]! - 3) < 1e-12)  // 0.5*4 + 0.5*2
    }

    @Test func rsiExtremes() {
        let up = Indicators.rsi((0..<30).map(Double.init), 14)
        #expect(up.last! == 100)
        let flatDown = Indicators.rsi((0..<30).map { 100 - Double($0) }, 14)
        #expect(flatDown.last! == 0)
        #expect(up[13] == nil && up[14] != nil)
    }

    @Test func macdShapes() {
        let close = (0..<60).map { 100 + sin(Double($0) / 5) }
        let m = Indicators.macd(close)
        #expect(m.macd.count == 60 && m.signal.count == 60)
        #expect(m.macd[24] == nil && m.macd[25] != nil)
        #expect(m.signal[32] == nil && m.signal[33] != nil)
        #expect(abs(m.histogram[50]! - (m.macd[50]! - m.signal[50]!)) < 1e-12)
    }

    @Test func vwapResetsDaily() {
        let bars = [bar(0, 1, 2, 0, 1, 10), bar(60, 1, 4, 2, 3, 10), bar(86_400, 5, 5, 5, 5, 1)]
        let v = Indicators.vwap(bars, anchorDaily: true)
        #expect(v[0] == 1 && v[1] == 2 && v[2] == 5)
    }
}

@Suite struct AggregationTests {
    @Test func fiveMinuteToFifteen() {
        let bars = (0..<6).map { i in bar(Double(i) * 300, Double(i), Double(i) + 1, Double(i) - 1, Double(i) + 0.5) }
        let out = BarAggregator.aggregate(bars, to: .m15)
        #expect(out.count == 2)
        #expect(out[0].open == 0 && out[0].close == 2.5 && out[0].high == 3 && out[0].low == -1 && out[0].volume == 3)
    }

    @Test func bestSource() {
        #expect(BarAggregator.bestSource(for: .h4, available: [.m1, .m5, .h1, .d1]) == .h1)
        #expect(BarAggregator.bestSource(for: .w1, available: [.d1]) == .d1)
        #expect(BarAggregator.bestSource(for: .m15, available: [.h1, .d1]) == nil)
    }

    @Test func heikinAshi() {
        let ha = BarAggregator.heikinAshi([bar(0, 10, 12, 8, 11), bar(60, 11, 13, 10, 12)])
        #expect(ha[0].close == 10.25 && ha[0].open == 10.5)
        #expect(ha[1].open == (10.5 + 10.25) / 2)
    }
}

@Suite struct JSONPathTests {
    @Test func paths() throws {
        let json = try JSONSerialization.jsonObject(with: Data(#"{"a":{"b":[{"c":1},{"c":2}]},"1. open":"5.5"}"#.utf8))
        #expect(JSONPath.double(JSONPath.value(json, "a.b[1].c")) == 2)
        #expect(JSONPath.double(JSONPath.value(json, "a.b[-1].c")) == 2)
        #expect(JSONPath.double(JSONPath.value(json, "1. open")) == 5.5)
        #expect(JSONPath.value(json, "a.x") == nil)
    }

    @Test func timeFormats() {
        #expect(TimeFormat.auto.parse(1_700_000_000)?.timeIntervalSince1970 == 1_700_000_000)
        #expect(TimeFormat.auto.parse(1_700_000_000_000.0)?.timeIntervalSince1970 == 1_700_000_000)
        #expect(TimeFormat.auto.parse("2024-01-02")?.timeIntervalSince1970 == 1_704_153_600)
        #expect(TimeFormat.auto.parse("2024-01-02 09:30:00")?.timeIntervalSince1970 == 1_704_187_800)
        #expect(TimeFormat.auto.parse("2024-01-02T09:30:00Z")?.timeIntervalSince1970 == 1_704_187_800)
    }
}

@Suite struct ProviderTests {
    @Test func customRowsOfArrays() async throws {
        let http = FakeHTTP()
        http.answers = [("klines", 200, "[[1704153600000,\"1\",\"3\",\"0.5\",\"2\",\"100\",0],[1704240000000,\"2\",\"4\",\"1\",\"3\",\"50\",0]]")]
        let p = CustomHTTPProvider(id: "x", name: "Binance", profile: ProviderTemplates.binance.config.http!,
                                   settings: ProviderSettings(), fetch: http.fetcher)
        let bars = try await p.bars(for: "BTCUSDT", interval: .d1,
                                    range: DateInterval(start: Date(timeIntervalSince1970: 1_704_000_000), end: Date(timeIntervalSince1970: 1_705_000_000)))
        #expect(bars.count == 2 && bars[1].close == 3 && bars[0].volume == 100)
        let url = http.requests[0].url!.absoluteString
        #expect(url.contains("symbol=BTCUSDT") && url.contains("interval=1d") && url.contains("startTime=1704000000000"))
    }

    @Test func customColumnsAndHeaders() async throws {
        var prof = CustomHTTPProfile()
        prof.baseURL = "https://my.server/api/"
        prof.headers = ["Authorization": "Bearer {apiKey}"]
        prof.barsURLTemplate = "bars?s={symbol}&i={interval}"
        prof.intervalNames = [.h1: "60"]
        prof.bars.layout = .columns
        prof.bars.listPath = "chart"
        let http = FakeHTTP()
        http.answers = [("my.server/api/bars", 200, #"{"chart":{"t":[1704153600,1704157200],"o":[1,2],"h":[2,3],"l":[0,1],"c":[1.5,2.5],"v":[10,20]}}"#)]
        let p = CustomHTTPProvider(id: "x", name: "Mine", profile: prof, settings: ProviderSettings(values: ["apiKey": "secret-key-123"]),
                                   fetch: http.fetcher)
        let bars = try await p.bars(for: "ACME", interval: .h1,
                                    range: DateInterval(start: Date(timeIntervalSince1970: 1_704_000_000), end: Date(timeIntervalSince1970: 1_705_000_000)))
        #expect(bars.map(\.close) == [1.5, 2.5])
        #expect(http.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer secret-key-123")
        #expect(http.requests[0].url!.absoluteString == "https://my.server/api/bars?s=ACME&i=60")
        // 4h is aggregated from 1h.
        let four = try await p.resolvedBars(for: "ACME", interval: .h4, range: DateInterval(start: Date(timeIntervalSince1970: 1_704_000_000), end: Date(timeIntervalSince1970: 1_705_000_000)))
        #expect(four.count == 1 && four[0].high == 3 && four[0].volume == 30)
    }

    @Test func alphaVantageKeyedByTime() async throws {
        let http = FakeHTTP()
        http.answers = [("TIME_SERIES_DAILY", 200, #"{"Time Series (Daily)":{"2024-01-03":{"1. open":"2","2. high":"3","3. low":"1","4. close":"2.5","5. volume":"7"},"2024-01-02":{"1. open":"1","2. high":"2","3. low":"0.5","4. close":"1.5","5. volume":"9"}}}"#),
                        ("GLOBAL_QUOTE", 200, #"{"Global Quote":{"01. symbol":"IBM","05. price":"190.5","08. previous close":"189.0"}}"#)]
        let p = CustomHTTPProvider(id: "av", name: "AV", profile: ProviderTemplates.alphaVantage.config.http!,
                                   settings: ProviderSettings(values: ["apiKey": "demo"]), fetch: http.fetcher)
        let bars = try await p.bars(for: "IBM", interval: .d1, range: DateInterval(start: Date(timeIntervalSince1970: 1_700_000_000), end: Date(timeIntervalSince1970: 1_710_000_000)))
        #expect(bars.map(\.close) == [1.5, 2.5])
        let q = try await p.quotes(for: ["IBM"])
        #expect(q.first?.price == 190.5 && q.first?.previousClose == 189)
    }

    @Test func eodhdParsesAndRedacts() async throws {
        let http = FakeHTTP()
        http.answers = [("eod/AAPL.US", 200, #"[{"date":"2024-01-02","open":1,"high":2,"low":0.5,"close":1.5,"adjusted_close":1.5,"volume":100}]"#),
                        ("real-time/AAPL.US", 200, #"[{"code":"AAPL.US","timestamp":1704200000,"close":190,"previousClose":"NA"},{"code":"MSFT.US","timestamp":1704200000,"close":370,"previousClose":365}]"#),
                        ("search/", 500, "boom api_token=topsecretkey")]
        let p = try EODHDProvider(id: "e", settings: ProviderSettings(values: ["apiKey": "topsecretkey"]), fetch: http.fetcher)
        let bars = try await p.bars(for: "AAPL.US", interval: .d1, range: DateInterval(start: Date(timeIntervalSince1970: 1_704_000_000), end: Date(timeIntervalSince1970: 1_705_000_000)))
        #expect(bars.count == 1 && bars[0].close == 1.5)
        let q = try await p.quotes(for: ["AAPL.US", "MSFT.US"])
        #expect(q.count == 2 && q[0].previousClose == nil && q[1].previousClose == 365)
        #expect(http.requests[1].url!.absoluteString.contains("s=MSFT.US"))
        await #expect(throws: ProviderError.self) { try await p.search("x") }
        do { _ = try await p.search("x") } catch { #expect(!error.localizedDescription.contains("topsecretkey")) }
    }

    @Test func registryReadsSecretsFromStore() throws {
        let secrets = MemorySecretStore()
        let c = ProviderConfiguration(id: "cfg", kind: ProviderRegistry.eodhd, name: "E")
        #expect(throws: ProviderError.self) { try ProviderRegistry.shared.make(c, secrets: secrets) }
        secrets.set("k", account: "cfg.apiKey")
        let p = try ProviderRegistry.shared.make(c, secrets: secrets)
        #expect(p.id == "cfg")
    }

    @Test func commandProvider() async throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("swa-test-\(UUID().uuidString).sh")
        try """
        #!/bin/sh
        case "$1" in
          quotes) echo "[{\\"symbol\\": \\"$2\\", \\"price\\": 42.5, \\"previousClose\\": 40}]" ;;
          bars) echo '[{"t": 1704153600, "o": 1, "h": 2, "l": 0.5, "c": 1.5, "v": 3}]' ;;
          search) echo "[{\\"symbol\\": \\"$SWA_APIKEY\\"}]" ;;
          *) echo "bad" >&2; exit 3 ;;
        esac
        """.write(to: script, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: script) }
        var prof = CommandProfile()
        prof.executable = "/bin/sh"
        prof.arguments = [script.path]
        let p = CommandProvider(id: "c", name: "C", profile: prof, settings: ProviderSettings(values: ["apiKey": "KEY1"]))
        let q = try await p.quotes(for: ["ACME"])
        #expect(q.first?.symbol == "ACME" && q.first?.price == 42.5)
        let b = try await p.bars(for: "ACME", interval: .d1, range: DateInterval(start: .distantPast, end: .now))
        #expect(b.first?.close == 1.5)
        let s = try await p.search("x")
        #expect(s.first?.symbol == "KEY1")
    }

    @Test func demoIsDeterministic() async throws {
        let p = DemoProvider()
        let r = DateInterval(start: Date(timeIntervalSince1970: 1_704_000_000), end: Date(timeIntervalSince1970: 1_704_086_400))
        let a = try await p.bars(for: "DEMO-TECH", interval: .h1, range: r)
        let b = try await p.bars(for: "DEMO-TECH", interval: .h1, range: r)
        #expect(a == b && a.count >= 24 && a.allSatisfy(\.isValid))
    }
}

@Suite struct PortfolioTests {
    let inst = Instrument(symbol: "ACME", providerID: "demo")
    func t(_ day: Double, _ k: Trade.Kind, _ q: Double, _ p: Double, fees: Double = 0) -> Trade {
        Trade(date: Date(timeIntervalSince1970: day * 86_400), kind: k, instrument: inst, quantity: q, price: p, fees: fees)
    }

    @Test func fifo() throws {
        let pos = try PortfolioMath.positions([t(1, .buy, 10, 10), t(2, .buy, 10, 20), t(3, .sell, 15, 30)], method: .fifo)[0]
        #expect(pos.quantity == 5 && pos.costBasis == 100)
        #expect(pos.realised == 15 * 30 - (100 + 100))
    }

    @Test func averageCost() throws {
        let pos = try PortfolioMath.positions([t(1, .buy, 10, 10), t(2, .buy, 10, 20), t(3, .sell, 15, 30)], method: .average)[0]
        #expect(pos.quantity == 5 && pos.costBasis == 75)
        #expect(pos.realised == 450 - 225)
    }

    @Test func feesAndDividends() throws {
        let pos = try PortfolioMath.positions([t(1, .buy, 10, 10, fees: 5), t(2, .dividend, 0, 3, fees: 1)], method: .fifo)[0]
        #expect(pos.costBasis == 105 && pos.realised == 2)
        #expect(pos.unrealised(11) == 5)
    }

    @Test func oversold() {
        #expect(throws: PortfolioError.self) { try PortfolioMath.positions([t(1, .sell, 1, 1)], method: .fifo) }
    }

    @Test func csvRoundTrip() throws {
        var a = t(1, .buy, 10, 10, fees: 1)
        a.note = "first, \"quoted\""
        a.taxBasis = 12.5
        let csv = PortfolioMath.exportCSV([a, t(2, .sell, 5, 12)])
        let back = try PortfolioMath.importCSV(csv)
        #expect(back.count == 2 && back[0].note == a.note && back[0].fees == 1 && back[1].kind == .sell)
        #expect(back[0].taxBasis == 12.5 && back[1].taxBasis == nil)
        #expect(back[0].instrument.id == inst.id)
    }
}

@Suite struct CacheTests {
    @Test func onlyFetchesNewBars() async throws {
        final class Counting: MarketDataProvider, @unchecked Sendable {
            let id = "count", displayName = "Count"
            var calls: [DateInterval] = []
            var capabilities: ProviderCapabilities { ProviderCapabilities(intervals: [.h1]) }
            func search(_ q: String) async throws -> [Instrument] { [] }
            func quotes(for s: [String]) async throws -> [Quote] { [] }
            func bars(for s: String, interval: BarInterval, range: DateInterval) async throws -> [Bar] {
                calls.append(range)
                return try await DemoProvider().bars(for: s, interval: interval, range: range)
            }
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swa-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = BarCache(directory: dir)
        let p = Counting()
        let start = Date(timeIntervalSince1970: 1_704_067_200)
        let r1 = DateInterval(start: start, end: start.addingTimeInterval(10 * 3_600))
        let a = try await cache.bars(provider: p, symbol: "X", interval: .h1, range: r1)
        let r2 = DateInterval(start: start, end: start.addingTimeInterval(20 * 3_600))
        let b = try await cache.bars(provider: p, symbol: "X", interval: .h1, range: r2)
        #expect(a.count == 11 && b.count == 21)
        #expect(p.calls.count == 2 && p.calls[1].start == start.addingTimeInterval(10 * 3_600))
    }

    /// A plan that only serves a year: a longer lookback keeps the cached year, falls back to a
    /// year on first load, and doesn't ask for the old span again the same day.
    @Test func limitedHistoryKeepsCacheAndAsksOnce() async throws {
        final class OneYear: MarketDataProvider, @unchecked Sendable {
            let id = "oneyear", displayName = "One year"
            let now: Date
            var calls: [DateInterval] = []
            init(now: Date) { self.now = now }
            var capabilities: ProviderCapabilities { ProviderCapabilities(intervals: [.d1]) }
            func search(_ q: String) async throws -> [Instrument] { [] }
            func quotes(for s: [String]) async throws -> [Quote] { [] }
            func bars(for s: String, interval: BarInterval, range: DateInterval) async throws -> [Bar] {
                calls.append(range)
                if range.start < now.addingTimeInterval(-400 * 86_400) { throw ProviderError.badResponse("only one year") }
                return try await DemoProvider().bars(for: s, interval: interval, range: range)
            }
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swa-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let now = Date(timeIntervalSince1970: 1_764_720_000)
        let p = OneYear(now: now)
        let twenty = DateInterval(start: now.addingTimeInterval(-20 * 365 * 86_400), end: now)

        // First load on 20 years: refused, then a year.
        let cache = BarCache(directory: dir)
        let a = try await cache.bars(provider: p, symbol: "X", interval: .d1, range: twenty, now: now)
        #expect(a.count > 200 && p.calls.count == 2)

        // Reopening (new cache instance, as after a restart): no second try at the old span.
        let again = BarCache(directory: dir)
        let later = now.addingTimeInterval(86_400 / 2)
        let b = try await again.bars(provider: p, symbol: "X", interval: .d1,
                                     range: DateInterval(start: twenty.start, end: later), now: later)
        #expect(b.count >= a.count && p.calls.count == 3 && p.calls[2].start >= a.last!.time)

        // A day later the old span is tried again; its failure keeps the cached bars.
        let dayAfter = now.addingTimeInterval(2 * 86_400)
        let c = try await again.bars(provider: p, symbol: "X", interval: .d1,
                                     range: DateInterval(start: twenty.start, end: dayAfter), now: dayAfter)
        #expect(c.count >= a.count && p.calls.count == 5)
    }
}

@Suite struct SecretTests {
    @Test func cachingReadsOnce() {
        let inner = MemorySecretStore()
        inner.set("k1", account: "a")
        let s = CachingSecretStore(inner)
        #expect(s.exists(account: "a") && !s.exists(account: "b"))
        #expect(inner.reads == 0)  // exists never reads the secret itself
        #expect(s.get(account: "a") == "k1" && s.get(account: "a") == "k1" && s.get(account: "b") == nil && s.get(account: "b") == nil)
        #expect(inner.reads == 2)
        s.set("k2", account: "a")
        #expect(s.get(account: "a") == "k2" && inner.reads == 2)
        s.set(nil, account: "a")
        #expect(s.get(account: "a") == nil && !s.exists(account: "a"))
    }
}

@Suite struct CostTests {
    @Test func rebelTiers() {
        let t = BrokerTariff.rebel
        #expect(t.commission(200, venue: .euronextAmsterdamParis) == 1)
        #expect(t.commission(1_000, venue: .euronextAmsterdamParis) == 2)
        #expect(t.commission(2_000, venue: .euronextAmsterdamParis) == 6)
        #expect(t.commission(2_000, venue: .euronextBrussels) == 3)
        #expect(t.commission(10_000, venue: .euronextAmsterdamParis) == 10)
        #expect(t.commission(15_000, venue: .euronextAmsterdamParis) == 20)
        #expect(t.commission(50_000, venue: .euronextAmsterdamParis) == 50)
        #expect(t.commission(5_000, venue: .xetra) == 15)
        #expect(t.commission(5_000, venue: .london) == nil)
        #expect(BrokerTariff.medirect.commission(50_000, venue: .xetra) == 0)
    }

    @Test func venues() {
        #expect(Venue.of("SPYL.AS") == .euronextAmsterdamParis)
        #expect(Venue.of("SXR8.XETRA") == .xetra)
        #expect(Venue.of("ABI.BR") == .euronextBrussels)
        #expect(Venue.of("CSPX.LSE") == .london)
    }

    @Test func tobRatesAndCaps() {
        #expect(abs(TOBCategory.eea.tax(10_000) - 12) < 1e-9)
        #expect(abs(TOBCategory.belgianRegistered.tax(10_000) - 132) < 1e-9)
        #expect(TOBCategory.eea.tax(5_000_000) == 1_300)
        #expect(TOBCategory.nonEEA.tax(1_000_000) == 1_600)
    }

    @Test func fullOrder() {
        let info = InstrumentCostInfo(tob: .eea, tobVerified: true, spreadPercent: 0.1)
        let c = CostCalculator.cost(amount: 10_000, side: .buy, symbol: "SPYL.AS", currency: "EUR", tariff: .rebel, info: info)
        #expect(c.commission == 10 && abs(c.tob - 12) < 1e-9 && c.fx == 0 && abs(c.spread - 5) < 1e-9)
        #expect(abs(c.total - 27) < 1e-9 && c.complete && c.notes.isEmpty)
        let usd = CostCalculator.cost(amount: 10_000, side: .buy, symbol: "CSPX.AS", currency: "USD", tariff: .medirect, info: InstrumentCostInfo())
        #expect(usd.fx == nil && !usd.complete && usd.notes.count == 2)
    }
}

@Suite struct CapitalGainsTests {
    let inst = Instrument(symbol: "SPYL.AS", providerID: "e")
    func d(_ y: Int, _ m: Int = 6) -> Date { Calendar.utcGregorian.date(from: DateComponents(year: y, month: m, day: 15))! }
    func trade(_ date: Date, _ k: Trade.Kind, _ q: Double, _ p: Double, basis: Double? = nil) -> Trade {
        Trade(date: date, kind: k, instrument: inst, quantity: q, price: p, taxBasis: basis)
    }

    @Test func yearsExemptionAndCarryForward() throws {
        let txs = [trade(d(2025), .buy, 1_000, 10), trade(d(2027), .sell, 500, 50), trade(d(2028), .sell, 100, 5)]
        let sales = try PortfolioMath.ledger(txs, method: .fifo).sales
        let ys = CapitalGainsTax.years(sales, rules: CapitalGainsRules(), through: 2028)
        #expect(ys.map(\.year) == [2026, 2027, 2028])
        #expect(ys[0].exemption == 10_000 && ys[0].net == 0)
        #expect(ys[1].exemption == 11_000)                 // 2026 unused → +1,000
        #expect(ys[1].gains == 20_000 && ys[1].taxable == 9_000)
        #expect(CapitalGainsTax.tax(ys[1], rules: CapitalGainsRules()) == 900)
        #expect(ys[2].exemption == 10_000 && ys[2].losses == 500)  // bonus used up in 2027
    }

    @Test func carryForwardCapsAtFifteen() {
        let ys = CapitalGainsTax.years([], rules: CapitalGainsRules(), through: 2033)
        #expect(ys.map(\.exemption) == [10_000, 11_000, 12_000, 13_000, 14_000, 15_000, 15_000, 15_000])
    }

    @Test func taxBasisAndPre2026() throws {
        // Bought in 2024 at 10, worth 40 on 31 Dec 2025 (tax basis); sold in 2026 at 50.
        // 10 units are sold in 2025, before the tax began; the other 90 in 2026.
        let txs = [trade(d(2024), .buy, 100, 10, basis: 40), trade(d(2025, 9), .sell, 10, 20), trade(d(2026), .sell, 90, 50)]
        let l = try PortfolioMath.ledger(txs, method: .fifo)
        let s2026 = l.sales.first { Calendar.utcGregorian.component(.year, from: $0.date) == 2026 }!
        #expect(s2026.gain == 3_600 && s2026.taxableGain == 900)
        let ys = CapitalGainsTax.years(l.sales, rules: CapitalGainsRules(), through: 2026)
        #expect(ys.count == 1 && ys[0].gains == 900)  // the 2025 sale is not counted
    }

    @Test func taxFreeUnits() {
        let lots = [Lot(date: d(2026, 1), quantity: 100, unitCost: 10, unitTaxCost: 10),
                    Lot(date: d(2026, 2), quantity: 100, unitCost: 30, unitTaxCost: 30)]
        // At 20: first lot gains 10/unit, second loses 10/unit.
        #expect(CapitalGainsTax.taxFreeUnits(lots: lots, price: 20, headroom: 500) == 200)  // all 200 → gain 0
        #expect(CapitalGainsTax.taxFreeUnits(lots: lots, price: 20, headroom: -1) == 0)
        let one = [Lot(date: d(2026), quantity: 1_000, unitCost: 10, unitTaxCost: 10)]
        #expect(CapitalGainsTax.taxFreeUnits(lots: one, price: 30, headroom: 10_000) == 500)
        #expect(CapitalGainsTax.taxFreeUnits(lots: one, price: 5, headroom: 0) == 1_000)
    }

    @Test func twoTaxpayers() {
        var r = CapitalGainsRules()
        r.taxpayers = 2
        #expect(CapitalGainsTax.years([], rules: r, through: 2027).map(\.exemption) == [20_000, 22_000])
    }
}

@Suite struct AlertTests {
    @Test func priceAndEdgeTrigger() {
        var rule = AlertRule(instrument: Instrument(symbol: "X", providerID: "d"), condition: .priceBelow(100))
        func tick(_ p: Double) -> Bool {
            let r = AlertEvaluator.read(rule.condition, price: p, previousClose: nil, closes: [])!
            let (next, fired) = AlertEvaluator.step(rule, reading: r)
            rule = next
            return fired
        }
        #expect(tick(101) == false)
        #expect(tick(99) == true)
        #expect(tick(98) == false)   // still below: no repeat
        #expect(tick(102) == false)  // re-arms
        #expect(tick(97) == true)
        rule.enabled = false
        #expect(tick(150) == false && tick(50) == false)
    }

    @Test func dropFromHigh() {
        let closes = (0..<300).map { 100 + Double($0) / 10 }  // high 129.9
        let r = AlertEvaluator.read(.dropFromHigh(percent: 10, days: 252), price: 116, previousClose: 129.9, closes: closes)!
        #expect(r.met)
        #expect(!AlertEvaluator.read(.dropFromHigh(percent: 10, days: 252), price: 120, previousClose: nil, closes: closes)!.met)
    }

    @Test func movingAverageAndRSI() {
        let closes = Array(repeating: 100.0, count: 199)
        #expect(AlertEvaluator.read(.aboveAverage(days: 200), price: 110, previousClose: 100, closes: closes)!.met)
        #expect(AlertEvaluator.read(.belowAverage(days: 200), price: 90, previousClose: 100, closes: closes)!.met)
        #expect(AlertEvaluator.read(.aboveAverage(days: 200), price: 110, previousClose: 100, closes: Array(closes.prefix(50))) == nil)
        let falling = (0..<40).map { 100 - Double($0) }
        #expect(AlertEvaluator.read(.rsiBelow(30), price: 59, previousClose: 60, closes: falling)!.met)
    }

    @Test func dayChange() {
        #expect(AlertEvaluator.read(.dayChangeBelow(percent: 3), price: 96, previousClose: 100, closes: [])!.met)
        #expect(!AlertEvaluator.read(.dayChangeBelow(percent: 3), price: 98, previousClose: 100, closes: [])!.met)
        #expect(AlertEvaluator.read(.dayChangeAbove(percent: 2), price: 98, previousClose: nil, closes: []) == nil)
    }

    @Test func conditionsRoundTrip() throws {
        let rules = AlertCondition.Kind.allCases.map {
            AlertRule(instrument: Instrument(symbol: "X", providerID: "d"), condition: .make($0, 50))
        }
        let back = try JSONDecoder.app.decode([AlertRule].self, from: JSONEncoder.app.encode(rules))
        #expect(back == rules)
    }
}

@Suite struct PersistenceTests {
    @Test func olderFileStillLoads() throws {
        // A data.json from before costs, tax and alerts existed.
        let old = #"{"activeProviderID":"demo","chart":{"bollinger":false,"ema":20,"interval":"1D","macd":false,"rsi":true,"showVolume":true,"sma":50,"style":"Candles","vwap":false},"costMethod":"FIFO","providers":[{"extraFields":[],"id":"demo","kind":"demo","name":"Demo","values":{}}],"refreshSeconds":30,"transactions":[],"watchlists":[{"id":"6B1F8E9A-0D2C-4B8E-9C1A-2F3E4D5C6B7A","items":[],"name":"W"}]}"#
        let d = try JSONDecoder.app.decode(AppData.self, from: Data(old.utf8))
        #expect(d.watchlists.first?.name == "W" && d.alerts.isEmpty && d.tariffs.count == BrokerTariff.builtIns.count && d.taxRules.rate == 0.10)
    }

    @Test func unreadableFileIsKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swa-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppDataStore(directory: dir)
        try Data("{not json".utf8).write(to: store.url)
        _ = store.load()
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files.contains { $0.hasPrefix("data.unreadable-") })
    }
}

@Suite struct TradingWindowTests {
    func utc(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    @Test func winterOverlapIs1530To1730Brussels() {
        let st = TradingWindow.status(at: utc("2026-12-03T15:00:00Z"))  // Thursday, 16:00 Brussels
        #expect(st.phase == .overlap)
        #expect(st.until == utc("2026-12-03T16:30:00Z"))
        #expect(st.todayOverlap?.start == utc("2026-12-03T14:30:00Z"))
    }

    @Test func usDaylightSavingWeeksStartAnHourEarlier() {
        // 10 March 2026: New York already on summer time, Brussels not yet → overlap from 14:30 Brussels.
        let o = TradingWindow.overlap(onBrusselsDayOf: utc("2026-03-10T12:00:00Z"))
        #expect(o?.start == utc("2026-03-10T13:30:00Z") && o?.end == utc("2026-03-10T16:30:00Z"))
    }

    @Test func weekendIsClosedUntilMonday() {
        let st = TradingWindow.status(at: utc("2026-12-05T12:00:00Z"))  // Saturday
        #expect(st.phase == .closed)
        #expect(st.nextOverlap == utc("2026-12-07T14:30:00Z"))
        let morning = TradingWindow.status(at: utc("2026-12-07T09:00:00Z"))  // Monday 10:00 Brussels
        #expect(morning.phase == .europe && morning.nextOverlap == utc("2026-12-07T14:30:00Z"))
    }
}

@Suite struct ContextTests {
    func bars(_ closes: [Double]) -> [Bar] {
        closes.enumerated().map { i, c in
            Bar(time: Date(timeIntervalSince1970: Double(i) * 86_400), open: c, high: c, low: c, close: c)
        }
    }

    @Test func drawdownsAreFoundAndRecovered() {
        let d = ContextAnalysis.drawdowns(bars([100, 110, 90, 80, 95, 111, 100, 105]), threshold: 10)
        #expect(d.count == 1)
        #expect(abs(d[0].depth - (80.0 / 110 - 1) * 100) < 1e-9)
        #expect(d[0].daysDown == 2 && d[0].daysToRecover == 2)
        let open = ContextAnalysis.drawdowns(bars([100, 120, 90, 95]), threshold: 10)
        #expect(open.count == 1 && open[0].recoveryDate == nil)
    }

    @Test func contextNumbers() {
        let b = bars(Array(repeating: 100.0, count: 250) + [120, 108])
        let c = ContextAnalysis.context(b, now: b.last!.time)!
        #expect(abs(c.fromHigh52 - -10) < 1e-9)
        #expect(abs(c.currentDrawdown - -10) < 1e-9)
        #expect(c.sma200 != nil)
    }
}

@Suite struct ComparisonTests {
    @Test func rebasesAndCompares() {
        let start = Date(timeIntervalSince1970: 0)
        func series(_ f: (Int) -> Double) -> [Bar] {
            (0..<400).map { i in let c = f(i); return Bar(time: start.addingTimeInterval(Double(i) * 86_400), open: c, high: c, low: c, close: c) }
        }
        let a = series { 50 * pow(1.001, Double($0)) * (1 + 0.01 * sin(Double($0))) }
        let b = series { 20 * pow(1.001, Double($0)) * (1 + 0.01 * sin(Double($0))) }
        let s = Comparison.commonStart([a, b], from: start.addingTimeInterval(10 * 86_400))!
        let na = Comparison.normalized(a, start: s), nb = Comparison.normalized(b, start: s)
        #expect(na.first?.value == 100 && abs(na.last!.value - nb.last!.value) < 1e-9)
        let st = Comparison.stats(nb, reference: na)!
        #expect(abs(st.correlation! - 1) < 1e-9 && abs(st.differenceToReference!) < 1e-9)
        #expect(st.annualReturn != nil && st.volatility != nil)
    }
}

@Suite struct RebalanceTests {
    func buys(_ lines: [RebalanceLine]) -> [String: Double] {
        Dictionary(uniqueKeysWithValues: lines.map { ($0.id, ($0.buy * 100).rounded() / 100) })
    }

    @Test func cashGoesToTheUnderweightFirst() {
        let h = [RebalanceHolding(id: "A", value: 600, target: 50), RebalanceHolding(id: "B", value: 200, target: 50)]
        #expect(buys(Rebalancer.plan(h, cash: 200)) == ["A": 0, "B": 200])
        #expect(buys(Rebalancer.plan(h, cash: 600)) == ["A": 100, "B": 500])
        let l = Rebalancer.plan(h, cash: 600)
        #expect(abs(l[0].weightAfter - 50) < 1e-6 && abs(l[0].weight - 75) < 1e-6)
    }

    @Test func smallOrdersAreDropped() {
        let h = [RebalanceHolding(id: "A", value: 500, target: 50), RebalanceHolding(id: "B", value: 480, target: 50)]
        #expect(buys(Rebalancer.plan(h, cash: 100)) == ["A": 40, "B": 60])
        #expect(buys(Rebalancer.plan(h, cash: 100, minOrder: 50)) == ["A": 0, "B": 100])
    }

    @Test func newHoldingWithZeroValue() {
        let h = [RebalanceHolding(id: "SPYL", value: 10_000, target: 50), RebalanceHolding(id: "XDEW", value: 0, target: 50)]
        #expect(buys(Rebalancer.plan(h, cash: 1_000)) == ["SPYL": 0, "XDEW": 1_000])
    }
}

@Suite struct BacktestTests {
    let zero = BrokerTariff(name: "Zero", venues: [.other: [CommissionTier(upTo: nil)]], fxFeePercent: 0)
    func flat(_ days: Int, price: (Int) -> Double = { _ in 10 }) -> [Bar] {
        let start = ISO8601DateFormatter().date(from: "2025-01-01T00:00:00Z")!
        return (0..<days).map { i in let c = price(i); return Bar(time: start.addingTimeInterval(Double(i) * 86_400), open: c, high: c, low: c, close: c) }
    }
    func plan(_ bars: [Bar], whole: Bool = false) -> BacktestPlan {
        BacktestPlan(monthly: 100, start: bars.first!.time, end: bars.last!.time, symbol: "X", currency: "EUR",
                     tariff: zero, info: InstrumentCostInfo(tob: .eea, spreadPercent: 0), wholeUnits: whole)
    }

    @Test func moneyIsConserved() {
        let b = flat(365)
        for s: BuyStrategy in [.lumpSum, .periodic(months: 1), .periodic(months: 3), .belowAverage(days: 50), .dip(percent: 5, days: 252)] {
            let r = Backtester.run(s, plan: plan(b), bars: b)!
            #expect(r.contributed == 1_200, "\(s.name)")
            #expect(abs(r.units * 10 + r.cash + r.costs - 1_200) < 1e-6, "\(s.name)")
        }
        let monthly = Backtester.run(.periodic(months: 1), plan: plan(b), bars: b)!
        #expect(monthly.orders == 12)
        // TOB 0.12% is the only cost here.
        #expect(abs(monthly.costs - 1_200 * 0.0012 / 1.0012) < 0.01)
        let quarterly = Backtester.run(.periodic(months: 3), plan: plan(b), bars: b)!
        #expect(quarterly.orders == 4)
    }

    @Test func wholeUnitsLeaveCash() {
        let b = flat(365, price: { _ in 30 })
        let r = Backtester.run(.periodic(months: 1), plan: plan(b, whole: true), bars: b)!
        #expect(r.units == r.units.rounded() && r.cash > 0 && r.cash < 30 * 2)
    }

    @Test func rulesWaitForTheirSignal() {
        // Falls 20% halfway: the dip rule buys only then, with all the cash collected so far.
        let b = flat(365, price: { $0 < 180 ? 10 : 8 })
        let r = Backtester.run(.dip(percent: 10, days: 252), plan: plan(b), bars: b)!
        #expect(r.orders >= 2 && r.units > 1_200 / 10)
        let lump = Backtester.run(.lumpSum, plan: plan(b), bars: b)!
        #expect(lump.finalValue < r.finalValue)
    }

    @Test func xirr() {
        let t0 = Date(timeIntervalSince1970: 0)
        let r = Backtester.xirr([(t0, -100), (t0.addingTimeInterval(365.25 * 86_400), 110)])!
        #expect(abs(r - 0.10) < 1e-6)
    }
}

@Suite struct IndicatorBuilderTests {
    func bars(_ closes: [Double]) -> [Bar] {
        closes.enumerated().map { i, c in Bar(time: Date(timeIntervalSince1970: Double(i) * 86_400), open: c, high: c + 1, low: c - 1, close: c, volume: 100) }
    }

    @Test func weightedAndHull() {
        let w = Indicators.wma([1, 2, 3, 4], 3)
        #expect(w[1] == nil && abs(w[2]! - (1 + 4 + 9) / 6.0) < 1e-12 && abs(w[3]! - (2 + 6 + 12) / 6.0) < 1e-12)
        // Hull follows a straight line exactly.
        let line = (0..<40).map(Double.init)
        let h = Indicators.hma(line, 9)
        #expect(abs(h.last!! - 39) < 1e-9)
    }

    @Test func stochasticAndChannel() {
        let b = bars([10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20])
        let st = Indicators.stochastic(b, 5, smoothK: 1, d: 3)
        // Close 20, window low 15 (16-1), high 21 → 5/6.
        #expect(abs(st.k.last!! - 5.0 / 6 * 100) < 1e-9 && st.d.last!! > 0)
        let ch = Indicators.donchian(b, 3)
        #expect(ch.upper.last!! == 21 && ch.lower.last!! == 17)
    }

    @Test func everyKindComputesAlignedLines() {
        let b = bars((0..<300).map { 100 + 10 * sin(Double($0) / 9) })
        for k in IndicatorKind.allCases {
            var spec = IndicatorSpec(kind: k)
            if k == .marketIndex { spec.index = "sp500" }   // its own bars come from outside
            let out = IndicatorEngine.compute(spec, bars: b, external: ["sp500": b])
            #expect(out.lines.count == out.spec.lineNames.count, "\(k)")
            for l in out.lines {
                #expect(l.values.count == b.count, "\(k) \(l.name)")
                if l.style != .marker { #expect(l.values.last! != nil, "\(k) \(l.name)") }
            }
        }
        let rsi = IndicatorEngine.compute(IndicatorSpec(kind: .rsi, smoothing: 5), bars: b)
        #expect(rsi.fixedRange == 0...100 && rsi.spec.label == "RSI 14 ~5")
    }

    @Test func oldChartSettingsBecomeSpecs() throws {
        var c = ChartSettings()
        c.sma = 200; c.ema = nil; c.rsi = true; c.macd = true
        #expect(c.specs.map(\.label) == ["SMA 200", "RSI 14", "MACD 12 26 9"])
        let old = try JSONDecoder.app.decode(ChartSettings.self, from: JSONEncoder.app.encode(c))
        #expect(old.indicators == nil && old.specs.count == 3)
        c.specs = [IndicatorSpec(kind: .movingAverage, maType: .hma, length: 21)]
        let back = try JSONDecoder.app.decode(ChartSettings.self, from: JSONEncoder.app.encode(c))
        #expect(back.specs.map(\.label) == ["HMA 21"])
    }
}

@Suite struct IndicatorAlertTests {
    func bars(_ closes: [Double]) -> [Bar] {
        closes.enumerated().map { i, c in Bar(time: Date(timeIntervalSince1970: Double(i) * 86_400), open: c, high: c, low: c, close: c) }
    }

    @Test func priceAgainstAverageAndLevels() {
        let b = bars(Array(repeating: 100.0, count: 30))
        let ma = IndicatorAlert.suggested(for: IndicatorSpec(kind: .movingAverage, length: 10))
        #expect(ma.text == "price falls below SMA 10")
        let r = AlertEvaluator.read(.indicator(ma), price: 95, previousClose: 100, closes: b.map(\.close), bars: b)!
        #expect(r.met)  // 95 < average of nine 100s and 95
        let r2 = AlertEvaluator.read(.indicator(ma), price: 101, previousClose: 100, closes: b.map(\.close), bars: b)!
        #expect(!r2.met)

        let rsi = IndicatorAlert(spec: IndicatorSpec(kind: .rsi), subject: .line(0), above: false, target: .value(30))
        let falling = bars((0..<40).map { 100 - Double($0) })
        #expect(AlertEvaluator.read(.indicator(rsi), price: 59, previousClose: 61, closes: falling.map(\.close), bars: falling)!.met)
    }

    @Test func lineAgainstLineAndRoundTrip() throws {
        let up = bars((0..<80).map { 100 + Double($0) * Double($0) / 50 })
        let macd = IndicatorAlert.suggested(for: IndicatorSpec(kind: .macd))
        #expect(macd.text == "MACD 12 26 9 rises above its signal line")
        let r = AlertEvaluator.read(.indicator(macd), price: up.last!.close + 5, previousClose: up.last!.close,
                                    closes: up.map(\.close), bars: up)!
        #expect(r.met)
        let rule = AlertRule(instrument: Instrument(symbol: "X", name: "", exchange: "", currency: "EUR", type: "", providerID: "p"),
                             condition: .indicator(macd))
        let back = try JSONDecoder.app.decode(AlertRule.self, from: JSONEncoder.app.encode(rule))
        #expect(back == rule)
    }
}

@Suite struct TriggerTests {
    func bars(_ closes: [Double]) -> [Bar] {
        closes.enumerated().map { i, c in Bar(time: Date(timeIntervalSince1970: Double(i) * 86_400), open: c, high: c, low: c, close: c) }
    }

    @Test func crossesAndRuns() {
        let b = bars([10, 11, 9, 8, 12, 13, 9, 11])
        let cross = TriggerRule(a: .price(.close), op: .crossesAbove, b: .value(10))
        let r = TriggerEngine.evaluate(cross, bars: b, outputs: [:])
        #expect(r.hits == [1, 4, 7])  // 10 → 11 counts: 10 is not above 10
        let above = TriggerRule(a: .price(.close), op: .isAbove, b: .value(10))
        let ra = TriggerEngine.evaluate(above, bars: b, outputs: [:])
        #expect(ra.hits == [1, 4, 7])
        #expect(TriggerEngine.runs(ra.holds) == [1...1, 4...5, 7...7])
    }

    @Test func lineOperandsAndMissingIndicator() {
        let b = bars((0..<60).map { 100 + 10 * sin(Double($0) / 5) })
        let fast = IndicatorSpec(kind: .movingAverage, length: 3), slow = IndicatorSpec(kind: .movingAverage, length: 10)
        let outs = Dictionary(uniqueKeysWithValues: [fast, slow].map { ($0.id, IndicatorEngine.compute($0, bars: b)) })
        let r = TriggerRule(a: .line(spec: fast.id, index: 0), op: .crossesBelow, b: .line(spec: slow.id, index: 0))
        let res = TriggerEngine.evaluate(r, bars: b, outputs: outs)
        #expect(res.hits.count >= 2 && res.hits.allSatisfy { $0 >= 10 })
        #expect(r.title(specs: [fast, slow]) == "SMA 3 crosses below SMA 10")
        let gone = TriggerEngine.evaluate(r, bars: b, outputs: [:])
        #expect(gone.hits.isEmpty)
    }

    @Test func scorecardAgainstAnyDay() {
        // Rises 1 a bar: every signal is followed by a gain, as is any day.
        let b = bars((0..<100).map { 100 + Double($0) })
        let s = SignalScorecard.score(hits: [10, 50, 95], bars: b, horizons: [5, 20])
        #expect(s[0].signals == 2 && s[0].positiveShare == 100)  // bar 95 has only 4 bars after it
        #expect(abs(s[0].averageReturn! - ((115.0 / 110 - 1) + (155.0 / 150 - 1)) / 2 * 100) < 1e-9)
        #expect(s[1].signals == 2 && s[1].baselineAverage != nil && s[1].edge != nil)
        let e = SignalScorecard.events(hits: [95], bars: b, horizons: [5])
        #expect(e[0].after == [nil])
    }

    @Test func triggerBecomesAlert() {
        let ma = IndicatorSpec(kind: .movingAverage, length: 200)
        let t = TriggerRule(a: .price(.close), op: .crossesBelow, b: .line(spec: ma.id, index: 0))
        let a = IndicatorAlert(trigger: t, specs: [ma])
        #expect(a?.text == "price falls below SMA 200")
        #expect(IndicatorAlert(trigger: TriggerRule(a: .price(.high), b: .line(spec: ma.id, index: 0)), specs: [ma]) == nil)
    }
}

@Suite struct PlanTests {
    let cal = PlanEngine.brussels
    func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
    func inst(_ s: String) -> Instrument { Instrument(symbol: s, name: s, exchange: "", currency: "EUR", type: "", providerID: "p") }

    @Test func buyDayMovesOffWeekends() {
        // 1 Nov 2026 is a Sunday → Monday 2 Nov.
        let d = PlanEngine.buyDate("2026-11", day: 1)!
        #expect(cal.component(.day, from: d) == 2)
        var plan = InvestmentPlan(startMonth: "2026-10")
        plan.buyDay = 1
        #expect(PlanEngine.state(plan, log: [], month: "2026-11", now: date("2026-11-01T12:00:00Z")) == .upcoming)
        #expect(PlanEngine.state(plan, log: [], month: "2026-11", now: date("2026-11-02T08:00:00Z")) == .due)
        let log = [PlanMonth(month: "2026-11", status: .done, date: .now, invested: 480)]
        #expect(PlanEngine.state(plan, log: log, month: "2026-11", now: date("2026-11-20T08:00:00Z")) == .done)
        #expect(PlanEngine.months(plan, through: date("2026-12-15T08:00:00Z")) == ["2026-12", "2026-11", "2026-10"])
        #expect(PlanEngine.carry(plan, log: log, before: "2026-12") == 20)
    }

    @Test func ordersUseWholeUnitsAndStayWithinCash() {
        let zero = BrokerTariff(name: "Zero", venues: [.other: [CommissionTier(upTo: nil, fixed: 1)]], fxFeePercent: 0)
        let a = inst("A"), b = inst("B")
        let o = PlanEngine.orders(cash: 1_000,
                                  holdings: [RebalanceHolding(id: a.id, value: 5_000, target: 50), RebalanceHolding(id: b.id, value: 4_000, target: 50)],
                                  instruments: [a.id: a, b.id: b], prices: [a.id: 30, b.id: 70], tariff: zero,
                                  info: { _ in InstrumentCostInfo(tob: .eea, spreadPercent: 0) }, wholeUnits: true, minOrder: 0)
        let spent = o.map { $0.amount + $0.cost.total }.reduce(0, +)
        #expect(spent <= 1_000 && 1_000 - spent < 70 + 2)
        #expect(o.allSatisfy { $0.units == $0.units.rounded() })
        #expect(o.first { $0.id == b.id }!.amount > o.first { $0.id == a.id }?.amount ?? 0)
        #expect(o[0].limit >= o[0].price)
    }
}

@Suite struct ChartTypeTests {
    func bars(_ closes: [Double]) -> [Bar] {
        closes.enumerated().map { i, c in Bar(time: Date(timeIntervalSince1970: Double(i) * 86_400), open: c, high: c, low: c, close: c, volume: 10) }
    }

    @Test func renkoTurnsOnTwoBoxes() {
        let r = BarAggregator.renko(bars([100, 101, 102, 103, 105, 104, 101, 100]), box: 1)
        #expect(r.box == 1)
        #expect(r.bricks.map(\.close) == [101, 102, 103, 104, 105, 103, 102, 101, 100])
        // The first brick down starts one box below the top: a turn needs two boxes.
        #expect(r.bricks[5].open == 104)
        #expect(r.bricks.map(\.volume).compactMap { $0 }.reduce(0, +) == 80)
    }

    @Test func kagiYangAfterNewHigh() {
        let k = BarAggregator.kagi(bars([100, 106, 110, 104, 103, 112, 100]), percent: 5)
        #expect(k.lines.map(\.open) == [100, 110, 103, 112])
        #expect(k.lines.map(\.close) == [110, 103, 112, 100])
        #expect(k.yang == [false, false, true, true])
    }

    @Test func rangeTriggers() {
        let b = bars([5, 12, 15, 25, 18, 9])
        let inside = TriggerRule(a: .price(.close), op: .isInside, b: .value(20), b2: .value(10))
        #expect(TriggerEngine.evaluate(inside, bars: b, outputs: [:]).hits == [1, 4])
        let outside = TriggerRule(a: .price(.close), op: .isOutside, b: .value(10), b2: .value(20))
        #expect(TriggerEngine.evaluate(outside, bars: b, outputs: [:]).hits == [3, 5])
        #expect(inside.title(specs: []) == "Price is between 20 and 10")
        #expect(IndicatorAlert(trigger: inside, specs: []) == nil)
    }
}

@Suite struct NewIndicatorTests {
    let day = 86_400.0

    @Test func vwmaWeightsByVolume() {
        let v = Indicators.vwma([10, 20, 30], [1, 1, 2], 2)
        #expect(v[0] == nil)
        #expect(v[1] == 15)
        #expect(abs(v[2]! - (20 + 60) / 3.0) < 1e-12)
        // Without volume it is the simple average.
        #expect(MAType.vwma.apply([1, 2, 3], 2) == Indicators.sma([1, 2, 3], 2))
    }

    @Test func anchoredVWAPRestartsWithBands() {
        // 2026-12-01 is a Tuesday; the 7th a Monday (new week).
        let t0 = TimeFormat.date.parse("2026-12-01")!
        let bars: [Bar] = (0..<10).map { (i: Int) -> Bar in
            let p = Double(10 + i)
            return Bar(time: t0.addingTimeInterval(Double(i) * day), open: 10, high: p, low: p, close: p, volume: 1)
        }
        let w = Indicators.vwap(bars, anchor: .week, bands: 1)
        #expect(w.vwap[5] == 12.5)              // Sunday the 6th: the mean of 10…15
        #expect(w.vwap[6] == 16)                // Monday the 7th restarts
        #expect(w.upper[6] == 16 && w.lower[6] == 16)
        #expect(w.upper[7]! > w.vwap[7]!)
        let opens = Indicators.periodOpen(bars, anchor: .week)
        #expect(opens[5] == 10 && opens[6] == 10)  // every bar opens at 10
        let mo = Indicators.periodOpen(bars.map { var b = $0; b.open = b.close; return b }, anchor: .week)
        #expect(mo[5] == 10 && mo[6] == 16)
    }

    @Test func divergenceMarkedWhenConfirmed() {
        // Two swing lows: the second is lower in price, but the oscillator is higher there.
        let lows: [Double] = [10, 9, 8, 9, 10, 11, 10, 9, 7, 9, 10, 11]
        let bars = lows.enumerated().map { i, l in Bar(time: Date(timeIntervalSince1970: Double(i) * day), open: l + 1, high: l + 2, low: l, close: l + 1) }
        var osc = [Double?](repeating: 50, count: lows.count)
        osc[2] = 20; osc[8] = 30
        let d = Indicators.divergences(price: bars, oscillator: osc, pivot: 2, lookBack: 20)
        #expect(d.bullish.enumerated().compactMap { $0.element == nil ? nil : $0.offset } == [10])
        #expect(d.bullish[10] == 30)
        #expect(d.bearish.allSatisfy { $0 == nil })
    }

    @Test func volumeProfileRows() {
        let bars = [Bar(time: .now, open: 0, high: 10, low: 0, close: 5, volume: 100),
                    Bar(time: .now, open: 0, high: 2, low: 0, close: 1, volume: 50)]
        let p = Indicators.volumeProfile(bars, rows: 5)!
        #expect(p.step == 2)
        #expect(p.volume.reduce(0, +) == 150)
        #expect(p.volume.firstIndex(of: p.volume.max()!) == 0)
    }

    @Test func newKindsComputeAligned() {
        let bars = (0..<300).map { i in Bar(time: Date(timeIntervalSince1970: Double(i) * day), open: 100, high: 101 + sin(Double(i) / 7),
                                            low: 99 + sin(Double(i) / 9), close: 100 + 5 * sin(Double(i) / 8), volume: 1_000) }
        for k in [IndicatorKind.periodOpen, .volumeProfile, .rsiDivergence, .fill] {
            let o = IndicatorEngine.compute(IndicatorSpec(kind: k), bars: bars)
            #expect(o.lines.count == IndicatorSpec(kind: k).lineNames.count)
            #expect(o.lines.allSatisfy { $0.values.count == bars.count })
        }
        var v = IndicatorSpec(kind: .vwap)
        v.bands = 2
        #expect(IndicatorEngine.compute(v, bars: bars).lines.count == 3)
        #expect(v.label == "VWAP ±2σ")
    }
}

@Suite struct DrawingTests {
    let bars = (0..<10).map { Bar(time: Date(timeIntervalSince1970: Double($0) * 86_400), open: 1, high: 1, low: 1, close: 1) }

    @Test func anchorsMapToBarsAndBeyond() {
        #expect(ChartPosition.index(of: Date(timeIntervalSince1970: 3 * 86_400), in: bars, interval: 86_400) == 3)
        // Between bars: the next bar.
        #expect(ChartPosition.index(of: Date(timeIntervalSince1970: 3.5 * 86_400), in: bars, interval: 86_400) == 4)
        // Past the last bar: whole intervals on.
        #expect(ChartPosition.index(of: Date(timeIntervalSince1970: 12 * 86_400), in: bars, interval: 86_400) == 12)
        #expect(ChartPosition.time(of: 12, in: bars, interval: 86_400) == Date(timeIntervalSince1970: 12 * 86_400))
        #expect(ChartPosition.time(of: 4, in: bars, interval: 86_400) == bars[4].time)
    }

    @Test func fibonacciAndProjection() {
        let d = Drawing(tool: .fibonacci, anchors: [DrawingAnchor(time: .now, price: 100), DrawingAnchor(time: .now, price: 200)])
        let f = d.fibPrices
        #expect(f.first!.price == 200 && f.last!.price == 100)
        #expect(f.first { $0.level == 0.5 }!.price == 150)
        #expect(Drawing.project(x: 4, x1: 0, y1: 10, x2: 2, y2: 20) == 30)
        #expect(Drawing.project(x: 4, x1: 1, y1: 10, x2: 1, y2: 20) == nil)
    }

    @Test func drawingsSurviveSaving() throws {
        var data = AppData.initial
        data.drawings["x:Y"] = [Drawing(tool: .horizontal, anchors: [DrawingAnchor(time: Date(timeIntervalSince1970: 0), price: 42)], note: "support")]
        let back = try JSONDecoder.app.decode(AppData.self, from: JSONEncoder.app.encode(data))
        #expect(back.drawings["x:Y"]?.first?.note == "support")
        #expect(back.drawings["x:Y"]?.first?.title == "Level 42.00" || back.drawings["x:Y"]?.first?.title == "Level 42,00")
    }
}

@Suite struct ChartSetupTests {
    @Test func ownSetupPerSymbol() throws {
        var d = AppData.initial
        d.chart.specs = [IndicatorSpec(kind: .rsi)]
        d.setOwnSetup(true, for: "A")
        // A starts from the general setup, then changes on its own.
        var a = d.chart(for: "A")
        a.specs.append(IndicatorSpec(kind: .macd))
        d.setChart(a, for: "A")
        #expect(d.chart(for: "A").specs.count == 2)
        #expect(d.chart(for: "B").specs.count == 1)
        #expect(d.chart.specs.count == 1)
        // B has no setup of its own: its changes go to the general one.
        var b = d.chart(for: "B")
        b.style = .renko
        d.setChart(b, for: "B")
        #expect(d.chart.style == .renko && d.chart(for: "A").style == .candles)
        let back = try JSONDecoder.app.decode(AppData.self, from: JSONEncoder.app.encode(d))
        #expect(back.chart(for: "A").specs.count == 2)
        d.setOwnSetup(false, for: "A")
        #expect(d.chart(for: "A").specs.count == 1)
    }
}

@Suite struct FXTests {
    let xml = """
    <gesmes:Envelope><Cube><Cube time='2026-12-01'><Cube currency='USD' rate='1.0500'/><Cube currency='GBP' rate='0.8400'/></Cube>
    <Cube time='2026-12-02'><Cube currency='USD' rate='1.0000'/><Cube currency='GBP' rate='0.8000'/></Cube></Cube></gesmes:Envelope>
    """

    @Test func parsesAndCrossesThroughTheEuro() throws {
        let t = ECBRates.parse(xml)
        #expect(t.days.count == 2)
        #expect(t.factor(from: "USD", to: "EUR") == 1)                     // latest: 1 USD per EUR
        #expect(t.factor(from: "EUR", to: "EUR") == 1)
        let d1 = TimeFormat.date.parse("2026-12-01")!
        #expect(abs(t.factor(from: "USD", to: "EUR", on: d1)! - 1 / 1.05) < 1e-12)
        // Pence: 1000 GBX = 10 GBP = 12.5 EUR at 0.80.
        #expect(abs(1000 * t.factor(from: "GBX", to: "EUR")! - 12.5) < 1e-9)
        #expect(abs(t.factor(from: "GBP", to: "USD")! - 1.25) < 1e-12)
        #expect(t.factor(from: "XYZ", to: "EUR") == nil)
        // Before the first day: the first day's rates; after the last: the last.
        #expect(t.factor(from: "USD", to: "EUR", on: d1.addingTimeInterval(-86_400 * 5)) == t.factor(from: "USD", to: "EUR", on: d1))
    }

    @Test func tradesConvertAtTheirDate() {
        let t = ECBRates.parse(xml)
        let inst = Instrument(symbol: "CSPX.AS", currency: "USD", providerID: "p")
        let buy = Trade(date: TimeFormat.date.parse("2026-12-01")!, kind: .buy, instrument: inst, quantity: 2, price: 105, fees: 3)
        let (c, missing) = PortfolioMath.converted([buy], to: "EUR", fx: t)
        #expect(missing.isEmpty)
        #expect(abs(c[0].price - 100) < 1e-9 && c[0].fees == 3)
        let odd = Trade(date: .now, kind: .buy, instrument: Instrument(symbol: "X", currency: "XYZ", providerID: "p"), quantity: 1, price: 1)
        #expect(PortfolioMath.converted([odd], to: "EUR", fx: t).missing == ["p:X"])
        // Fees in an account currency without a rate: the trade is reported, not silently mixed.
        #expect(PortfolioMath.converted([buy], to: "EUR", fx: t, feesIn: "XYZ").missing == [buy.instrument.id])
        #expect(PortfolioMath.converted([buy], to: "EUR", fx: t, feesIn: "EUR").missing.isEmpty)
    }
}

@Suite struct AdvisorTests {
    let dec = TimeFormat.date.parse("2026-12-03")!
    func snap(_ hs: [AdvisorHolding], headroom: Double? = nil, due: Bool = false) -> AdvisorSnapshot {
        AdvisorSnapshot(date: dec, holdings: hs, minOrder: 100, planDue: due, taxYear: 2026, taxHeadroom: headroom)
    }

    @Test func newCashGoesToTheUnderweightFirst() {
        var p = InvestorProfile()
        p.cashToInvest = 1_000
        let s = snap([AdvisorHolding(id: "a", symbol: "A", value: 7_000, target: 50, basePrice: 100),
                      AdvisorHolding(id: "b", symbol: "B", value: 3_000, target: 50, basePrice: 50)])
        let r = AdvisorRules.suggestions(s, profile: p)
        let buys = r.filter { $0.action == .buy && $0.amount != nil && $0.title.hasPrefix("Buy") }
        #expect(buys.count == 1 && buys[0].symbol == "B" && abs(buys[0].amount! - 1_000) < 1e-6 && buys[0].units == 20)
        // 70/30 is 20 points off: B flagged under target, A paused (no selling by default).
        #expect(r.contains { $0.action == .hold && $0.symbol == "A" })
        #expect(!r.contains { $0.action == .sell })
        p.avoidSelling = false
        #expect(AdvisorRules.suggestions(s, profile: p).contains { $0.action == .sell && $0.symbol == "A" })
    }

    @Test func taxAllowanceAndPlanAndMissingTargets() {
        let s = snap([AdvisorHolding(id: "a", symbol: "A", units: 10, value: 20_000, basePrice: 2_000, taxFreeUnits: 4, unrealisedTaxGain: 8_000)],
                     headroom: 3_000, due: true)
        let r = AdvisorRules.suggestions(s, profile: InvestorProfile())
        #expect(r.first?.title == "Set a target mix")
        #expect(r.contains { $0.title == "This month's plan is due" })
        let tax = r.first { $0.title.contains("tax-free allowance") }
        #expect(tax?.units == 4 && tax?.priority == 2)  // December: urgent
        var off = InvestorProfile()
        off.useTaxAllowance = false
        #expect(!AdvisorRules.suggestions(s, profile: off).contains { $0.title.contains("tax-free") })
    }

    @Test func horizonShapesTheAdviceAfterAFall() {
        let s = snap([AdvisorHolding(id: "a", symbol: "A", value: 1_000, target: 100, fromHigh52: -25)])
        #expect(AdvisorRules.suggestions(s, profile: InvestorProfile()).contains { $0.action == .hold && $0.symbol == "A" })
        var short = InvestorProfile()
        short.horizonYears = 2
        let r = AdvisorRules.suggestions(s, profile: short)
        #expect(r.contains { $0.action == .review && $0.symbol == "A" } && r.contains { $0.title == "Short horizon" })
    }

    @Test func parsesAFencedReply() {
        let text = """
        Sure:
        ```json
        {"summary": "Keep going.", "actions": [{"action": "BUY", "symbol": "SPYL", "amount": "500", "units": null, "title": "Buy SPYL", "reason": "Below target"},
                                               {"action": "wait", "symbol": "null", "title": "Check costs", "reason": ""}],
         "cautions": ["Prices move."]}
        ```
        """
        let r = AdvisorPrompt.parse(text)!
        #expect(r.summary == "Keep going." && r.cautions == ["Prices move."])
        #expect(r.suggestions.count == 2 && r.suggestions[0].action == .buy && r.suggestions[0].amount == 500 && r.suggestions[0].units == nil)
        #expect(r.suggestions[1].action == .review && r.suggestions[1].symbol == nil)
        #expect(AdvisorPrompt.parse("no json here") == nil)
        let s = snap([AdvisorHolding(id: "a", symbol: "A", value: 1, target: 1)])
        #expect(AdvisorPrompt.user(s, profile: InvestorProfile(), rules: []).contains("\"symbol\" : \"A\""))
    }

    @Test func eachProviderRequestAndAnswer() async throws {
        let http = FakeHTTP()
        http.answers = [
            ("anthropic.com", 200, #"{"model":"claude-opus-5-5","stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"{\"summary\":\"a\"}"}]}"#),
            ("openai.com", 200, #"{"model":"gpt-5","choices":[{"message":{"content":"{\"summary\":\"o\"}"},"finish_reason":"stop"}]}"#),
            ("mistral.ai", 200, #"{"choices":[{"message":{"content":"m"}}]}"#),
            ("googleapis.com", 200, #"{"candidates":[{"content":{"parts":[{"text":"g"}]}}]}"#),
            ("localhost", 200, #"{"model":"llama3.1","message":{"content":"l"}}"#),
        ]
        var s = LLMSettings()
        for (k, want) in [(LLMKind.anthropic, #"{"summary":"a"}"#), (.openAI, #"{"summary":"o"}"#), (.mistral, "m"), (.gemini, "g"), (.ollama, "l")] {
            s.kind = k
            let a = try await LLMClient.complete(system: "sys", user: "hi", settings: s, key: k.needsKey ? "KEY" : nil, fetch: http.fetcher)
            #expect(a.text == want)
        }
        let r = http.requests[0]
        #expect(r.value(forHTTPHeaderField: "x-api-key") == "KEY" && r.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
        let body = try JSONSerialization.jsonObject(with: r.httpBody!) as! [String: Any]
        #expect(body["model"] as? String == "claude-opus-5-5" && body["system"] as? String == "sys" && body["temperature"] == nil)
        #expect(http.requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer KEY")
        #expect(http.requests[3].url!.absoluteString.contains("models/gemini-2.5-pro:generateContent"))
        #expect(http.requests[3].value(forHTTPHeaderField: "x-goog-api-key") == "KEY")
        #expect(http.requests[4].url!.absoluteString == "http://localhost:11434/api/chat")
    }

    @Test func errorsNeverCarryTheKey() async {
        let http = FakeHTTP()
        http.answers = [("anthropic.com", 401, #"{"error":{"message":"invalid x-api-key SECRET123"}}"#)]
        do {
            _ = try await LLMClient.complete(system: "", user: "", settings: LLMSettings(), key: "SECRET123", fetch: http.fetcher)
            Issue.record("expected an error")
        } catch {
            #expect(!error.localizedDescription.contains("SECRET123"))
            #expect(error.localizedDescription.contains("401"))
        }
        await #expect(throws: LLMError.noKey(LLMKind.anthropic.rawValue)) {
            try await LLMClient.complete(system: "", user: "", settings: LLMSettings(), key: nil, fetch: http.fetcher)
        }
        http.answers = [("anthropic.com", 200, #"{"stop_reason":"refusal","stop_details":{"type":"refusal","explanation":"no"},"content":[]}"#)]
        await #expect(throws: LLMError.refused("no")) {
            try await LLMClient.complete(system: "", user: "", settings: LLMSettings(), key: "k", fetch: http.fetcher)
        }
    }
}

@Suite struct EODHDPlanTests {
    @Test func accountFeedsDecideIntraday() {
        var f = PlanFeatures(keyHash: "h")
        EODHDPlan.applyAccount(["subscriptionType": "free", "availableDataFeeds": ["EOD Historical Data", "Fundamentals"]], to: &f)
        #expect(f.subscription == "free" && f.feedsKnown && f.intraday == .no && f.intradayNote.contains("no intraday"))
        var g = PlanFeatures(keyHash: "h")
        EODHDPlan.applyAccount(["subscriptionType": "commercial", "availableDataFeeds": ["All World Extended"]], to: &g)
        #expect(g.intraday == .yes)
        var u = PlanFeatures(keyHash: "h")
        EODHDPlan.applyAccount(["subscriptionType": "test"], to: &u)  // no feed list: stays unknown
        #expect(!u.feedsKnown && u.intraday == .unknown)
        #expect(EODHDPlan.keyHash("abc") == EODHDPlan.keyHash("abc") && EODHDPlan.keyHash("abc").count == 16 && EODHDPlan.keyHash("abc") != "abc")
    }

    @Test func streamTestAnswers() {
        #expect(EODHDPlan.probeAnswer(#"{"status_code":200,"message":"Authorized"}"#)?.0 == .yes)
        #expect(EODHDPlan.probeAnswer(#"{"status":403,"message":"Server error"}"#)?.0 == .no)
        #expect(EODHDPlan.probeAnswer(#"{"s":"AAPL","p":190.1,"t":1700000000000}"#)?.0 == .yes)
        #expect(EODHDPlan.probeAnswer("hello") == nil)
        #expect(EODHDPlan.probeAnswer(#"{"other":1}"#) == nil)
    }

    @Test func refusalsNeedOneUSOrTwoSymbols() {
        var f = PlanFeatures(keyHash: "h")
        EODHDPlan.intradayRefused(symbol: "SPYL.XETRA", to: &f)
        #expect(f.intraday == .unknown)
        EODHDPlan.intradayRefused(symbol: "SPYL.XETRA", to: &f)  // the same symbol again does not count twice
        #expect(f.intraday == .unknown)
        EODHDPlan.intradayRefused(symbol: "CSPX.AS", to: &f)
        #expect(f.intraday == .no)
        var g = PlanFeatures(keyHash: "h")
        EODHDPlan.intradayRefused(symbol: "AAPL.US", to: &g)
        #expect(g.intraday == .no)
        var h = PlanFeatures(keyHash: "h")
        EODHDPlan.intradayServed(to: &h)
        #expect(h.intraday == .yes)
        EODHDPlan.intradayRefused(symbol: "AAPL.US", to: &h)  // served once: a later 403 is about that market
        #expect(h.intraday == .no)
    }

    @Test func streamSymbolsAndTicks() {
        #expect(EODHDPlan.stream(for: "AAPL.US")! == (.us, "AAPL"))
        #expect(EODHDPlan.stream(for: "BTC-USD.CC")! == (.crypto, "BTC-USD"))
        #expect(EODHDPlan.stream(for: "EURUSD.FOREX")! == (.forex, "EURUSD"))
        #expect(EODHDPlan.stream(for: "SPYL.XETRA") == nil)
        let t = EODHDPlan.tick(#"{"s":"AAPL","p":190.5,"v":10,"t":1700000000000}"#, stream: .us)!
        #expect(t.code == "AAPL" && t.price == 190.5 && t.time == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(EODHDPlan.tick(#"{"s":"EURUSD","a":1.1,"b":1.0,"t":1}"#, stream: .forex)?.price == 1.05)
        #expect(EODHDPlan.tick(#"{"status_code":200,"message":"Authorized"}"#, stream: .us) == nil)
    }

    @Test func providerFollowsThePlan() async throws {
        let http = FakeHTTP()
        http.answers = [("intraday/", 403, #"{"message":"Forbidden"}"#)]
        let open = try EODHDProvider(id: "e", settings: ProviderSettings(values: ["apiKey": "k"]), fetch: http.fetcher)
        #expect(open.capabilities.intervals.contains(.m5) && !open.capabilities.streaming)
        let range = DateInterval(start: .now.addingTimeInterval(-86_400), end: .now)
        do {
            _ = try await open.bars(for: "AAPL.US", interval: .m5, range: range)
            Issue.record("expected a refusal")
        } catch ProviderError.notInPlan {
        } catch { Issue.record("wrong error \(error)") }
        let locked = try EODHDProvider(id: "e", settings: ProviderSettings(values: ["apiKey": "k", "plan.intraday": "no", "plan.realtime": "yes"]),
                                       fetch: http.fetcher)
        #expect(!locked.capabilities.intervals.contains(.m5) && locked.capabilities.intervals.contains(.d1) && locked.capabilities.streaming)
        let before = http.requests.count
        do {
            _ = try await locked.bars(for: "AAPL.US", interval: .h1, range: range)
            Issue.record("expected a refusal")
        } catch ProviderError.notInPlan {
        } catch { Issue.record("wrong error \(error)") }
        #expect(http.requests.count == before)  // locked: no request spent
    }

    @Test func oldFilesLoadWithoutPlanFeatures() throws {
        var d = AppData.initial
        d.planFeatures["eodhd"] = PlanFeatures(keyHash: "x")
        let json = try JSONEncoder().encode(d)
        #expect(try JSONDecoder().decode(AppData.self, from: json).planFeatures["eodhd"]?.keyHash == "x")
        var obj = try JSONSerialization.jsonObject(with: json) as! [String: Any]
        obj["planFeatures"] = nil
        obj["profile"] = nil
        obj["llm"] = nil
        let old = try JSONDecoder().decode(AppData.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(old.planFeatures.isEmpty && old.llm.kind == .anthropic && old.profile.horizonYears == 10)
    }
}

@Suite struct CashAndSplitTests {
    let inst = Instrument(symbol: "AAPL.US", currency: "USD", providerID: "e")
    let lse = Instrument(symbol: "VUSA.LSE", currency: "GBX", providerID: "e")
    func d(_ s: String) -> Date { TimeFormat.date.parse(s)! }

    @Test func splitKeepsCostAndScalesLots() throws {
        let txs = [Trade(date: d("2020-01-02"), kind: .buy, instrument: inst, quantity: 10, price: 400, fees: 0),
                   Trade(date: d("2020-08-31"), kind: .split, instrument: inst, quantity: 4, price: 0),
                   Trade(date: d("2021-01-04"), kind: .sell, instrument: inst, quantity: 30, price: 130, fees: 0)]
        let l = try PortfolioMath.ledger(txs, method: .fifo)
        let p = l.positions[0]
        #expect(p.quantity == 10 && abs(p.costBasis - 1_000) < 1e-9)  // 40 units at 100, 30 sold
        #expect(abs(l.sales[0].cost - 3_000) < 1e-9 && abs(l.sales[0].gain - 900) < 1e-9)
        #expect(l.openLots[inst.id]![0].unitCost == 100)
        // Without the split, selling 30 is more than held.
        #expect(throws: PortfolioError.self) { try PortfolioMath.ledger([txs[0], txs[2]], method: .fifo) }
    }

    @Test func cashLedgerByCurrency() throws {
        let txs = [Trade(date: d("2026-01-02"), kind: .deposit, instrument: .cash("EUR"), quantity: 1, price: 5_000),
                   Trade(date: d("2026-01-02"), kind: .deposit, instrument: .cash("USD"), quantity: 1, price: 2_000),
                   Trade(date: d("2026-01-03"), kind: .buy, instrument: inst, quantity: 5, price: 200, fees: 1),
                   Trade(date: d("2026-01-04"), kind: .buy, instrument: lse, quantity: 10, price: 9_000, fees: 0),   // 9000p = £90
                   Trade(date: d("2026-02-01"), kind: .dividend, instrument: inst, quantity: 0, price: 10, fees: 1.5),
                   Trade(date: d("2026-02-02"), kind: .interest, instrument: .cash("EUR"), quantity: 1, price: 12, fees: 3.6),
                   Trade(date: d("2026-02-03"), kind: .charge, instrument: .cash("EUR"), quantity: 1, price: 15),
                   Trade(date: d("2026-02-04"), kind: .withdrawal, instrument: .cash("EUR"), quantity: 1, price: 1_000)]
        let l = try PortfolioMath.ledger(txs, method: .fifo)
        #expect(l.hasCashAccount)
        #expect(abs(l.cash["USD"]! - (2_000 - 1_001 + 8.5)) < 1e-9)
        #expect(abs(l.cash["GBP"]! - -900) < 1e-9)
        #expect(abs(l.cash["EUR"]! - (5_000 + 8.4 - 15 - 1_000)) < 1e-9)
        #expect(abs(l.interest - 8.4) < 1e-9 && l.costs == 15)
        #expect(l.positions.count == 2 && !l.positions.contains { $0.instrument.isCash })
        let csv = PortfolioMath.exportCSV(txs)
        #expect(try PortfolioMath.importCSV(csv).map(\.kind) == txs.sorted { $0.date < $1.date }.map(\.kind))
    }

    @Test func splitSuggestionsSkipKnownAndEarlier() {
        let buy = Trade(date: d("2020-01-02"), kind: .buy, instrument: inst, quantity: 10, price: 400)
        let splits = [StockSplit(date: d("2014-06-09"), ratio: 7, label: "7-for-1"),
                      StockSplit(date: d("2020-08-31"), ratio: 4, label: "4-for-1")]
        let s = PortfolioMath.splitSuggestions(splits, instrument: inst, trades: [buy])
        #expect(s.count == 1 && s[0].quantity == 4 && s[0].kind == .split)
        #expect(PortfolioMath.splitSuggestions(splits, instrument: inst, trades: [buy] + s).isEmpty)
        let parsed = EODHDProvider.parseSplits([["date": "2020-08-31", "split": "4.000000/1.000000"], ["date": "2024-01-02", "split": "1/10"]])
        #expect(parsed.count == 2 && parsed[0].ratio == 4 && parsed[0].label == "4-for-1" && parsed[1].ratio == 0.1)
    }

    @Test func advisorSeesCash() {
        let s = AdvisorSnapshot(holdings: [AdvisorHolding(id: "a", symbol: "A", value: 1_000, target: 100)], minOrder: 250, taxYear: 2026, cashBalance: 3_000)
        #expect(AdvisorRules.suggestions(s, profile: InvestorProfile()).contains { $0.title.contains("cash on the account") })
    }
}

@Suite struct TriggerEventTests {
    func bars(_ closes: [Double]) -> [Bar] {
        closes.enumerated().map { i, c in Bar(time: Date(timeIntervalSince1970: Double(i) * 86_400), open: c, high: c, low: c, close: c) }
    }

    @Test func firesOnlyOnTheNewestBar() {
        let rule = TriggerRule(name: "Above 10", b: .value(10))
        let b1 = bars([8, 9, 11, 12])          // crossed on bar 2, not the newest
        let r1 = TriggerEngine.evaluate(rule, bars: b1, outputs: [:])
        #expect(TriggerLog.newestBar([r1], bars: b1, specs: [], instrumentID: "x", symbol: "X", interval: .d1, chart: "Own chart").isEmpty)
        let b2 = bars([8, 9, 9.5, 11])
        let r2 = TriggerEngine.evaluate(rule, bars: b2, outputs: [:])
        let ev = TriggerLog.newestBar([r2], bars: b2, specs: [], instrumentID: "x", symbol: "X", interval: .d1, chart: "Own chart")
        #expect(ev.count == 1 && ev[0].price == 11 && ev[0].rule == "Above 10" && ev[0].interval == "1D")
    }

    @Test func logIsDedupedAndCapped() {
        let rule = UUID()
        func ev(_ day: Double, _ sym: String = "x") -> TriggerEvent {
            TriggerEvent(date: .now, instrumentID: sym, symbol: sym, ruleID: rule, rule: "r",
                         barTime: Date(timeIntervalSince1970: day * 86_400), interval: "1D", price: 1, chart: "General chart")
        }
        var log: [TriggerEvent] = []
        #expect(TriggerLog.add([ev(1)], to: &log).count == 1)
        #expect(TriggerLog.add([ev(1)], to: &log).isEmpty)       // same bar again
        #expect(TriggerLog.add([ev(1, "y"), ev(2)], to: &log).count == 2)
        #expect(log.first?.barTime == Date(timeIntervalSince1970: 2 * 86_400))
        TriggerLog.add((3..<600).map { ev(Double($0)) }, to: &log)
        #expect(log.count == TriggerLog.cap)
    }

    @Test func livePriceFoldsIntoToday() {
        let b = bars([10, 11])
        let same = TriggerLog.withLive(b, includesToday: true, price: 13)
        #expect(same.count == 2 && same[1].close == 13 && same[1].high == 13)
        let added = TriggerLog.withLive(b, includesToday: false, price: 9, now: Date(timeIntervalSince1970: 5 * 86_400 + 3_600))
        #expect(added.count == 3 && added[2].close == 9 && added[2].time == Date(timeIntervalSince1970: 5 * 86_400))
    }
}

@Suite struct DrawingLayerTests {
    let a = DrawingAnchor(time: .now, price: 1)

    @Test func renderedFollowsLayerOrderVisibilityAndOpacity() {
        let low = DrawingLayer.standard
        var top = DrawingLayer(name: "Top", opacity: 0.4)
        let hidden = DrawingLayer(name: "Hidden", visible: false)
        let d1 = Drawing(tool: .horizontal, anchors: [a], layer: top.id)
        let d2 = Drawing(tool: .horizontal, anchors: [a])                        // no layer: the first
        let d3 = Drawing(tool: .horizontal, anchors: [a], layer: hidden.id)
        let d4 = Drawing(tool: .horizontal, anchors: [a], visible: false, layer: top.id)
        let d5 = Drawing(tool: .horizontal, anchors: [a], layer: UUID())         // layer gone: the first
        let r = DrawingLayers.rendered([d1, d2, d3, d4, d5], layers: [low, top, hidden])
        #expect(r.map(\.drawing.id) == [d2.id, d5.id, d1.id])
        #expect(r.last?.opacity == 0.4)
        top.visible = false
        #expect(DrawingLayers.rendered([d1], layers: [low, top]).isEmpty)
    }

    @Test func lockedLayersKeepTheirDrawingsAndRefuseNewOnes() {
        let open = DrawingLayer.standard
        let locked = DrawingLayer(name: "Kept", locked: true)
        let d1 = Drawing(tool: .horizontal, anchors: [a])
        let d2 = Drawing(tool: .horizontal, anchors: [a], layer: locked.id)
        #expect(DrawingLayers.removeAll([d1, d2], layers: [open, locked]).map(\.id) == [d2.id])
        #expect(DrawingLayers.target(locked.id, in: [open, locked]) == open.id)
        #expect(DrawingLayers.target(nil, in: [locked]) == nil)
        #expect(DrawingLayers.resolve(nil) == [.standard])
    }

    @Test func oldFilesDecode() throws {
        let json = ##"{"id":"6F0B3D8E-2B57-4A43-9A4B-6E1B0C1D2E3F","tool":"Horizontal line","anchors":[{"time":"2026-01-02T00:00:00Z","price":5}],"color":"#007AFF","width":1.5,"dashed":false,"visible":true,"note":""}"##
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        let d = try dec.decode(Drawing.self, from: Data(json.utf8))
        #expect(d.layer == nil)
        let l = try dec.decode(DrawingLayer.self, from: Data(#"{"id":"6F0B3D8E-2B57-4A43-9A4B-6E1B0C1D2E3F","opacity":5}"#.utf8))
        #expect(l.opacity == 1 && l.name == "Drawings" && !l.locked)
    }
}

/// Records what the planner sent; answers by path.
actor PlannerTransport {
    var sent: [String] = []
    var gate: CheckedContinuation<Void, Never>?
    var holdFirst = false
    func record(_ u: URL) { sent.append(u.path + (u.query.map { "?" + $0 } ?? "")) }
    func answer(_ r: URLRequest) async -> (Data, Int) {
        record(r.url!)
        if r.url!.path.hasSuffix("/user") {
            return (Data(#"{"subscriptionType":"free","apiRequests":15,"dailyRateLimit":100,"extraLimit":0,"apiRequestsDate":"2026-12-03"}"#.utf8), 200)
        }
        try? await Task.sleep(for: .milliseconds(30))
        return (Data("[]".utf8), 200)
    }
}

@Suite struct EODHDPlannerTests {
    static let noon = Date(timeIntervalSince1970: 1_796_299_200)   // 2026-12-03 12:00 GMT
    func url(_ p: String) -> URLRequest { URLRequest(url: URL(string: "https://eodhd.com/api/\(p)&api_token=k&fmt=json")!) }
    func planner(_ t: PlannerTransport, maxActive: Int = 6) -> EODHDPlanner {
        EODHDPlanner(transport: { await t.answer($0) }, maxActive: maxActive, perMinute: 60_000,
                     now: { Self.noon }, sleep: { _ in })
    }

    @Test func costs() {
        #expect(EODHDPlanner.cost(URL(string: "https://eodhd.com/api/user?api_token=k")!) == 0)
        #expect(EODHDPlanner.cost(URL(string: "https://eodhd.com/api/eod/AAPL.US?from=x")!) == 1)
        #expect(EODHDPlanner.cost(URL(string: "https://eodhd.com/api/intraday/AAPL.US?x=1")!) == 5)
        #expect(EODHDPlanner.cost(URL(string: "https://eodhd.com/api/real-time/A.US?s=B.US,C.US")!) == 3)
        #expect(EODHDPlanner.cost(URL(string: "https://eodhd.com/api/fundamentals/A.US")!) == 10)
    }

    @Test func userSetsTheAllowanceAndCallsCount() async throws {
        let t = PlannerTransport(), p = planner(t)
        _ = try await p.fetch(url("user?x=1"))
        var b = await p.currentBudget()
        #expect(b.limit == 100 && b.used == 15 && b.subscription == "free" && b.reserve == 10)
        _ = try await p.fetch(url("eod/A.US?x=1"))
        _ = try await p.fetch(url("intraday/A.US?x=1"))
        b = await p.currentBudget()
        #expect(b.used == 21 && b.remaining == 79)
    }

    @Test func callsAreTalliedByPurpose() async throws {
        let t = PlannerTransport(), p = planner(t)
        _ = try await p.fetch(url("user?x=1"))                                      // free: not in the list
        _ = try await p.fetch(url("eod/A.US?x=1"))
        _ = try await p.fetch(url("intraday/A.US?x=1"))
        _ = try await RequestPriority.$current.withValue(.refresh) { try await p.fetch(url("real-time/A.US?s=B.US,C.US")) }
        _ = try await RequestPriority.$current.withValue(.background) { try await p.fetch(url("real-time/D.US?x=1")) }
        let b = await p.currentBudget()
        #expect(b.spent == ["daily prices for charts and values": 1, "intraday prices for charts (5 each)": 5,
                            "price refreshes every few minutes (1 per symbol each time)": 3,
                            "alert and trigger checks (1 per symbol)": 1])
        #expect(b.used == 15 + 10)
    }

    @Test func symbolsAllowedByARefresh() {
        var b = APIBudget()
        #expect(b.symbolsAllowed(asked: false) == .max)          // allowance not known yet
        b.dailyLimit = 20; b.usedAtSync = 18                     // 2 left, reserve 2
        #expect(b.symbolsAllowed(asked: true) == 2)
        #expect(b.symbolsAllowed(asked: false) == 0)
        b.usedAtSync = 10
        #expect(b.symbolsAllowed(asked: false) == 8)
        b.usedAtSync = 25
        #expect(b.symbolsAllowed(asked: true) == 0)
    }

    @Test func identicalRequestsShareOneCall() async throws {
        let t = PlannerTransport(), p = planner(t)
        async let a = p.fetch(url("eod/A.US?x=1"))
        async let b = p.fetch(url("eod/A.US?x=1"))
        _ = try await (a, b)
        #expect(await t.sent.count == 1)
    }

    @Test func backgroundIsHeldBackToKeepTheReserve() async throws {
        let t = PlannerTransport(), p = planner(t)
        _ = try await p.fetch(url("user?x=1"))      // 85 left
        await p.setReserve(percent: 80)             // capped at 50%: 50 kept
        for i in 0..<7 { _ = try await p.fetch(url("intraday/S\(i).US?x=1")) }   // 35 spent: 50 left
        do {
            _ = try await RequestPriority.$current.withValue(.background) { try await p.fetch(url("intraday/A.US?x=1")) }
            Issue.record("expected it to be held back")
        } catch let e as ProviderError {
            guard case .heldBack = e else { Issue.record("wrong error \(e)"); return }
        }
        // What you open still goes.
        let (_, s) = try await p.fetch(url("intraday/A.US?x=2"))
        #expect(s == 200)
        #expect(await p.currentBudget().heldBack == 1)
    }

    @Test func waitingRequestsGoByPriority() async throws {
        let t = PlannerTransport(), p = planner(t, maxActive: 1)
        // One slot: the first takes it; then background, refresh and interactive wait.
        async let first: (Data, Int) = p.fetch(url("eod/FIRST.US?x=1"))
        try await Task.sleep(for: .milliseconds(5))
        async let bg: (Data, Int) = RequestPriority.$current.withValue(.background) { try await p.fetch(url("eod/BG.US?x=1")) }
        try await Task.sleep(for: .milliseconds(5))
        async let rf: (Data, Int) = RequestPriority.$current.withValue(.refresh) { try await p.fetch(url("eod/RF.US?x=1")) }
        try await Task.sleep(for: .milliseconds(5))
        async let ui: (Data, Int) = p.fetch(url("eod/UI.US?x=1"))
        _ = try await (first, bg, rf, ui)
        let order = await t.sent.map { $0.components(separatedBy: "/").last!.components(separatedBy: "?").first! }
        #expect(order == ["FIRST.US", "UI.US", "RF.US", "BG.US"])
    }

    @Test func spentListSurvivesARestart() async throws {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("spent-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: f) }
        EODHDPlanner.spentFile = f
        let t = PlannerTransport()
        func make() -> EODHDPlanner {
            EODHDPlanner(keyHash: "h1", transport: { await t.answer($0) }, perMinute: 60_000, now: { Self.noon }, sleep: { _ in })
        }
        _ = try await make().fetch(url("eod/A.US?x=1"))
        _ = try await make().fetch(url("intraday/A.US?x=1"))   // after a "restart": added to the same list
        let spent = await make().currentBudget().spent
        #expect(spent["daily prices for charts and values"] == 1)
        #expect(spent["intraday prices for charts (5 each)"] == 5)
        // Another day starts empty.
        let tomorrow = EODHDPlanner(keyHash: "h1", transport: { await t.answer($0) }, now: { Self.noon.addingTimeInterval(86_400) }, sleep: { _ in })
        #expect(await tomorrow.currentBudget().spent.isEmpty)
    }

    @Test func exhaustedRefusesAllButInteractive() async throws {
        let t = PlannerTransport(), p = EODHDPlanner(transport: { r in
            await t.record(r.url!)
            return (Data("limit".utf8), 402)
        }, perMinute: 60_000, now: { Self.noon }, sleep: { _ in })
        _ = try await p.fetch(url("eod/A.US?x=1"))
        #expect(await p.currentBudget().exhausted)
        let (_, s) = try await RequestPriority.$current.withValue(.refresh) { try await p.fetch(url("eod/B.US?x=1")) }
        #expect(s == 402)
        #expect(await t.sent.count == 1)            // not sent
        _ = try await p.fetch(url("eod/C.US?x=1"))  // you asked: tried anyway
        #expect(await t.sent.count == 2)
    }
}

@Suite struct LocalAPITests {
    static let d0 = Date(timeIntervalSince1970: 1_796_256_000)   // 2026-12-03 00:00 UTC
    func store() -> LocalStore {
        let daily = (0..<5).map { i in Bar(time: Self.d0.addingTimeInterval(Double(i - 4) * 86_400), open: 10, high: 12, low: 9, close: 10 + Double(i), volume: 1000) }
        let m5 = (0..<3).map { i in Bar(time: Self.d0.addingTimeInterval(36_000 + Double(i) * 300), open: 1, high: 1, low: 1, close: 1) }
        return LocalStore(bars: { _, iv in iv == .d1 ? daily : iv == .m5 ? m5 : [] },
                          quotes: ["AAPL.US": Quote(symbol: "AAPL.US", price: 110, previousClose: 100, time: Self.d0)],
                          instruments: [Instrument(symbol: "AAPL.US", name: "Apple Inc", exchange: "US", currency: "USD", type: "Common Stock", providerID: "p"),
                                        Instrument(symbol: "SPYL.XETRA", name: "SPDR S&P 500", exchange: "XETRA", currency: "EUR", type: "ETF", providerID: "p")],
                          splits: { _ in [StockSplit(date: Self.d0.addingTimeInterval(-86_400 * 100), ratio: 4, label: "4-for-1")] })
    }

    @Test func eodAndIntradayInTheAPIsShape() throws {
        let eod = LocalAPI.run(.eod, "AAPL.US", from: Self.d0.addingTimeInterval(-2 * 86_400), to: Self.d0, store: store()) as! [[String: Any]]
        #expect(eod.count == 3)
        #expect(eod.last?["date"] as? String == "2026-12-03" && (eod.last?["close"] as? NSDecimalNumber)?.doubleValue == 14 && eod.last?["volume"] as? Int == 1000)
        let intra = LocalAPI.run(.intraday, "AAPL.US", from: Self.d0, to: Self.d0, interval: .m5, store: store()) as! [[String: Any]]
        #expect(intra.count == 3 && intra[0]["datetime"] as? String == "2026-12-03 10:00:00" && intra[0]["gmtoffset"] as? Int == 0)
    }

    @Test func quotesSearchListsSplitsCoverage() {
        let rt = LocalAPI.run(.realTime, "aapl.us", from: .now, to: .now, store: store()) as! [String: Any]
        #expect((rt["close"] as? NSDecimalNumber)?.doubleValue == 110 && (rt["change_p"] as? NSDecimalNumber)?.doubleValue == 10)
        let found = LocalAPI.run(.search, "apple", from: .now, to: .now, store: store()) as! [[String: Any]]
        #expect(found.count == 1 && found[0]["Code"] as? String == "AAPL" && found[0]["Exchange"] as? String == "US")
        let list = LocalAPI.run(.exchangeSymbolList, "xetra", from: .now, to: .now, store: store()) as! [[String: Any]]
        #expect(list.map { $0["Code"] as? String } == ["SPYL"])
        let sp = LocalAPI.run(.splits, "AAPL.US", from: Self.d0.addingTimeInterval(-86_400 * 365), to: Self.d0, store: store()) as! [[String: Any]]
        #expect(sp.first?["split"] as? String == "4.000000/1.000000")
        let cov = LocalAPI.run(.coverage, "AAPL.US", from: .now, to: .now, store: store()) as! [[String: Any]]
        #expect(cov.map { $0["interval"] as? String } == ["5m", "1D"])
        #expect(LocalAPI.text(cov).contains("\"bars\" : 5"))
        let text = LocalAPI.text(LocalAPI.run(.realTime, "AAPL.US", from: .now, to: .now,
            store: LocalStore(bars: { _, _ in [] }, quotes: ["AAPL.US": Quote(symbol: "AAPL.US", price: 109.24)], instruments: [], splits: { _ in nil })))
        #expect(text.contains("109.24") && !text.contains("109.2399"))
    }

    @Test func inventoryListsWhatIsStored() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("bc-\(UUID())")
        let cache = BarCache(directory: dir)
        let fake = DemoProvider(id: "demo")
        _ = try await cache.bars(provider: fake, symbol: "DEMO_X.US", interval: .d1,
                                 range: DateInterval(start: .now.addingTimeInterval(-20 * 86_400), end: .now))
        let inv = await cache.inventory(providers: ["demo", "other"])
        #expect(inv.count == 1 && inv[0].symbol == "DEMO_X.US" && inv[0].interval == .d1 && inv[0].bars > 5 && inv[0].bytes > 0)
        await cache.storeSplits([StockSplit(date: .now, ratio: 2, label: "2-for-1")], provider: "demo", symbol: "DEMO_X.US")
        #expect(await cache.storedSplits(provider: "demo", symbol: "DEMO_X.US")?.first?.ratio == 2)
        await cache.remove(provider: "demo", symbol: "DEMO_X.US", interval: .d1)
        #expect(await cache.inventory(providers: ["demo"]).isEmpty)
        try? FileManager.default.removeItem(at: dir)
    }
}

@Suite struct CrudFixTests {
    let inst = Instrument(symbol: "ACME", providerID: "demo")

    @Test func sameDayBuyCountsBeforeSellWhateverTheTime() throws {
        let day = Calendar.current.startOfDay(for: TimeFormat.date.parse("2026-11-03")!)
        let sell = Trade(date: day.addingTimeInterval(10 * 3600), kind: .sell, instrument: inst, quantity: 5, price: 12)
        let buy = Trade(date: day.addingTimeInterval(11 * 3600), kind: .buy, instrument: inst, quantity: 5, price: 10)
        #expect(PortfolioMath.chronological([sell, buy]).map(\.kind) == [.buy, .sell])
        let l = try PortfolioMath.ledger([sell, buy], method: .fifo)
        #expect(l.sales.count == 1)
    }

    @Test func importSkipsHeaderOnlyWhenPresentAndFindsDuplicates() throws {
        let row = "2026-11-03,Buy,demo,ACME,Acme,EUR,5,10,1,first"
        #expect(try PortfolioMath.importCSV(row + "\n").count == 1)
        let withHeader = try PortfolioMath.importCSV(PortfolioMath.header + "\n" + row + "\n")
        #expect(withHeader.count == 1)
        let again = try PortfolioMath.importCSV(row)
        #expect(PortfolioMath.sameTrade(withHeader[0], again[0]))
    }

    @Test func feesAreInTheAccountCurrency() throws {
        // 10 × 500 pence with €5 fees, at 0.85 GBP per EUR (85 pence per euro).
        let lse = Instrument(symbol: "VUSA.L", currency: "GBp", providerID: "demo")
        let buy = Trade(date: .now, kind: .buy, instrument: lse, quantity: 10, price: 500, fees: 5)
        let fees = PortfolioMath.FeeCurrency(account: "EUR") { to, _ in to == "GBp" ? 85 : 1 }
        let l = try PortfolioMath.ledger([buy], method: .fifo, fees: fees)
        #expect(abs(l.positions[0].costBasis - 5_425) < 1e-9)          // pence: 5000 + €5 as 425p
        #expect(abs((l.cash["GBP"] ?? 0) + 50) < 1e-9)                  // the shares, in pounds
        #expect(abs((l.cash["EUR"] ?? 0) + 5) < 1e-9)                   // the fee, from the euro account
        let zero = Trade(date: .now, kind: .buy, instrument: lse, quantity: 0, price: 500, fees: 5)
        #expect(try PortfolioMath.ledger([zero], method: .fifo, fees: fees).cash.isEmpty)
    }

    @Test func monthsBetweenStopAndRestart() {
        #expect(PlanEngine.monthsBetween("2026-11", "2027-02") == ["2026-11", "2026-12", "2027-01"])
        #expect(PlanEngine.monthsBetween("2026-12", "2026-12").isEmpty)
    }

    @Test func oldPlanLogStillDecodes() throws {
        let json = #"{"month":"2026-11","status":"Done","date":"2026-11-05T10:00:00Z","invested":480,"note":""}"#
        let m = try JSONDecoder.app.decode(PlanMonth.self, from: Data(json.utf8))
        #expect(m.trades == nil && m.invested == 480)
    }

    @Test func removingAnIndicatorTakesItsTriggersAndFills() {
        let fast = IndicatorSpec(kind: .movingAverage, length: 50), slow = IndicatorSpec(kind: .movingAverage, length: 200)
        var fill = IndicatorSpec(kind: .fill)
        fill.fill = FillSpec(a: .line(spec: fast.id, index: 0), b: .line(spec: slow.id, index: 0))
        var c = ChartSettings()
        c.specs = [fast, slow, fill]
        let cross = TriggerRule(name: "Golden", a: .line(spec: fast.id, index: 0), b: .line(spec: slow.id, index: 0))
        let price = TriggerRule(name: "Above 10", b: .value(10))
        c.triggerRules = [cross, price]
        let d = c.dependents(of: slow.id)
        #expect(d.rules.map(\.id) == [cross.id] && d.fills.map(\.id) == [fill.id])
        #expect(cross.isBroken(specs: [fast]) && !cross.isBroken(specs: c.specs))
        #expect(TriggerRule(a: .line(spec: fast.id, index: 3), b: .value(1)).isBroken(specs: c.specs))   // no 4th line
        c.removeSpec(slow.id)
        #expect(c.specs.map(\.id) == [fast.id] && c.triggerRules.map(\.id) == [price.id])
    }

    @Test func removedProviderDataIsListedAndRemovable() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swa-cache-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let cache = BarCache(directory: dir)
        let bar = [Bar(time: Date(timeIntervalSince1970: 86_400), open: 1, high: 1, low: 1, close: 1)]
        await cache.store("gone-1_ACME_1D", bar)
        await cache.store("demo_ACME_1D", bar)
        let listed = await cache.inventory(providers: ["demo"])
        #expect(Set(listed.map(\.provider)) == ["demo", "gone-1"])
        await cache.removeAll(provider: "gone-1")
        #expect(await cache.inventory(providers: ["demo"]).map(\.provider) == ["demo"])
    }

    @Test func csvKeepsNotesWithLineBreaksAndQuotes() throws {
        let t = Trade(date: TimeFormat.date.parse("2026-11-03")!, kind: .buy, instrument: inst, quantity: 5, price: 10,
                      fees: 1, note: "first line\nsecond, with \"quotes\"")
        let back = try PortfolioMath.importCSV(PortfolioMath.exportCSV([t, t]))
        #expect(back.count == 2 && back[0].note == t.note && back[1].quantity == 5)
        #expect(throws: PortfolioError.self) { try PortfolioMath.importCSV("2026-11-03,Buy,demo\n") }
    }

    @Test func csvStrayQuoteStaysInItsField() throws {
        let t = Trade(date: TimeFormat.date.parse("2026-11-03")!, kind: .buy, instrument: inst, quantity: 5, price: 10, note: "plainnote")
        // A hand-made file with a quote in the middle of an unquoted field.
        let csv = PortfolioMath.exportCSV([t, t]).replacingOccurrences(of: "plainnote", with: "5\" screen")
        let back = try PortfolioMath.importCSV(csv)
        #expect(back.count == 2 && back.allSatisfy { $0.note == "5\" screen" })
    }

    @Test func dismissedTriggerEventsStayAway() {
        let e = TriggerEvent(date: .now, instrumentID: "x", symbol: "X", ruleID: UUID(), rule: "r",
                             barTime: Date(timeIntervalSince1970: 86_400), interval: "1D", price: 1, chart: "General chart")
        var log: [TriggerEvent] = [], dismissed: [String] = []
        TriggerLog.add([e], to: &log)
        TriggerLog.dismiss(log, in: &dismissed)
        log.removeAll()
        var again = e; again.id = UUID(); again.date = .now
        #expect(TriggerLog.add([again], to: &log, dismissed: dismissed).isEmpty)
    }
}

@Suite struct LaunchBackupTests {
    @Test func keepsTheLastCopies() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("swbackup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = AppDataStore(directory: dir)
        #expect(store.backup() == nil)                       // nothing to copy yet
        try store.save(.initial)
        for i in 0..<5 { #expect(store.backup(now: Date(timeIntervalSince1970: Double(i) * 60), keep: 3) != nil) }
        let names = try FileManager.default.contentsOfDirectory(atPath: store.backupFolder.path).sorted()
        #expect(names.count == 3)
        #expect(names.first == "data-1970-01-01T00-02-00Z.json")
        #expect(store.load().providers == AppData.initial.providers)
    }
}
