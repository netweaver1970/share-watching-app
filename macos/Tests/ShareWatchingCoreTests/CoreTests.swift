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
        let csv = PortfolioMath.exportCSV([a, t(2, .sell, 5, 12)])
        let back = try PortfolioMath.importCSV(csv)
        #expect(back.count == 2 && back[0].note == a.note && back[0].fees == 1 && back[1].kind == .sell)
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
