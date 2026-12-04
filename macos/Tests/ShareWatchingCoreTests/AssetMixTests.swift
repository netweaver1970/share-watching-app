// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

/// Asset classes, the risk level they amount to, and the one list of banks and brokers.
@Suite struct AssetMixTests {
    func inst(_ name: String, type: String = "ETF", symbol: String = "X") -> Instrument {
        Instrument(symbol: symbol, name: name, type: type, providerID: "p")
    }

    @Test func guessesFromNameAndType() {
        #expect(AssetMix.guess(inst("iShares Core S&P 500 UCITS ETF")) == .only(.shares))
        #expect(AssetMix.guess(inst("Xtrackers IE Physical Gold ETC")) == .only(.gold))
        #expect(AssetMix.guess(inst("iShares Core Global Aggregate Bond UCITS ETF")) == .only(.bonds))
        #expect(AssetMix.guess(inst("Xtrackers II EUR Overnight Rate Swap")) == .only(.cash))
        #expect(AssetMix.guess(inst("Vanguard LifeStrategy 60% Equity UCITS ETF")) == AssetMix(shares: 60, bonds: 40))
        #expect(AssetMix.guess(.cash("EUR")) == .only(.cash))
        #expect(AssetMix.guess(inst("Some fund", type: "Bond")) == .only(.bonds))
        // Whole words, and a company's shares stay shares.
        #expect(AssetMix.guess(inst("iShares Global Timber & Forestry UCITS ETF")) == .only(.shares))
        #expect(AssetMix.guess(inst("Goldman Sachs ActiveBeta US Large Cap")) == .only(.shares))
        #expect(AssetMix.guess(inst("Barrick Gold Corp", type: "Common Stock")) == .only(.shares))
        #expect(AssetMix.guess(inst("Treasury Wine Estates", type: "Common Stock")) == .only(.shares))
        #expect(AssetMix.guess(inst("VanEck Gold Miners UCITS ETF")) == .only(.shares))
        #expect(AssetMix.guess(inst("iShares USD Treasury Bond 7-10yr")) == .only(.bonds))
    }

    @Test func splitAndLevel() {
        let spy = inst("S&P 500", symbol: "SPY"), gold = inst("Physical Gold", symbol: "GLD"), mixed = inst("Mixed", symbol: "MIX")
        let mix: (Instrument) -> AssetMix = { $0.id == mixed.id ? AssetMix(shares: 30, bonds: 30) : .guess($0) }
        // 3000 shares, 500 gold, 1000 mixed (half shares, half bonds), 1000 cash, an overdraft counts as nothing.
        let b = AssetBreakdown.of(holdings: [(spy, 3000), (gold, 500), (mixed, 1000)], cash: 1000,
                                  elsewhere: [(.cash, 4500)], mix: mix)
        #expect(b.total == 10_000)
        #expect(abs(b.percent(.shares) - 35) < 1e-9 && abs(b.percent(.bonds) - 5) < 1e-9)
        #expect(abs(b.percent(.gold) - 5) < 1e-9 && abs(b.percent(.cash) - 55) < 1e-9)
        #expect(b.level == .balanced)
        #expect(AssetBreakdown.of(holdings: [(spy, 100)], cash: -50, mix: mix).level == .growth)
        #expect(AssetBreakdown.of(holdings: [(spy, 30)], cash: 70, mix: mix).level == .cautious)
        #expect(AssetBreakdown.of(holdings: [], cash: 0, mix: mix).level == nil)
    }

    @Test func advisorComparesTheMixWithTheProfile() {
        var s = AdvisorSnapshot(holdings: [AdvisorHolding(id: "SPY", symbol: "SPY", value: 9000)], taxYear: 2026)
        s.assetSplit = ["Shares": 90, "Bonds": 0, "Gold": 0, "Cash": 10]
        s.portfolioRisk = .growth
        var p = InvestorProfile()
        p.risk = .cautious
        let rule = AdvisorRules.suggestions(s, profile: p).first { $0.title.contains("Your mix is Growth") }
        #expect(rule?.reason.contains("90") == true && rule?.reason.contains("Cautious") == true)
        p.risk = .growth
        #expect(!AdvisorRules.suggestions(s, profile: p).contains { $0.title.contains("Your mix is") })
    }

    @Test func minimumCommission() {
        let saxo = BrokerTariff.saxo
        #expect(saxo.commission(1000, venue: .euronextBrussels) == 2)       // 0.08% = 0.80, at least 2
        #expect(abs(saxo.commission(10_000, venue: .xetra)! - 8) < 1e-9)  // 0.08%
    }

    @Test func newBuiltInBanksAreAddedUnlessRemoved() throws {
        func load(_ extra: String) throws -> AppData {
            let json = #"{"activeProviderID":"demo","providers":[],"watchlists":[],"tariffs":[{"id":"rebel","name":"Belfius Re=Bel","venues":{},"withholdsTaxes":true,"note":"","source":""}]"# + extra + "}"
            return try JSONDecoder.app.decode(AppData.self, from: Data(json.utf8))
        }
        // An older file: MeDirect is always there; Saxo is new.
        let d = try load("")
        #expect(d.tariffs.map(\.id) == ["rebel", "medirect", "saxo"] && d.removedBuiltInBrokers.isEmpty)
        #expect(d.bank("rebel")?.website == BrokerTariff.rebel.website)
        let removed = try load(#","removedBuiltInBrokers":["saxo"]"#)
        #expect(removed.tariffs.map(\.id) == ["rebel", "medirect"])
        // Even when a file says MeDirect was removed, it comes back.
        let gone = try load(#","removedBuiltInBrokers":["medirect","saxo"]"#)
        #expect(gone.tariffs.map(\.id) == ["rebel", "medirect"] && gone.removedBuiltInBrokers == ["saxo"])
    }

    @Test func transactionsKeepTheirBank() throws {
        let t = Trade(date: Date(timeIntervalSince1970: 1_767_225_600), kind: .buy, instrument: inst("S&P 500", symbol: "SPY"),
                      quantity: 2, price: 100, broker: "saxo")
        let csv = PortfolioMath.exportCSV([t]) { $0 == "saxo" ? "Saxo Bank" : nil }
        #expect(csv.contains(",Saxo Bank"))
        #expect(try PortfolioMath.importCSV(csv).first?.broker == "Saxo Bank")
        // A file from before the bank column still reads.
        let old = "date,kind,provider,symbol,name,currency,quantity,price,fees,note,tax_basis\n2026-01-01,Buy,p,SPY,,USD,1,10,0,,\n"
        #expect(try PortfolioMath.importCSV(old).first?.broker == nil)
        // Saved data from before the field.
        let data = try JSONEncoder().encode(t)
        var obj = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        obj["broker"] = nil
        let back = try JSONDecoder().decode(Trade.self, from: JSONSerialization.data(withJSONObject: obj))
        #expect(back.broker == nil)
    }

    @Test func fillsAreBookedAtTheConnectionsBank() {
        let r = OrderRequest(instrument: inst("S&P 500", symbol: "SPY"), brokerInstrument: BrokerInstrument(ref: "1", symbol: "SPY"),
                             side: .buy, quantity: 1)
        let o = BrokerOrder(brokerID: "c1", brokerName: "Saxo Bank", practice: false, request: r, status: .working)
        let t = OrderBook.trade(OrderFill(date: .now, quantity: 1, price: 10, fees: 2), of: o, bank: "saxo")
        #expect(t.broker == "saxo")
        #expect(SaxoBroker.sim.bankID == "saxo" && SaxoBroker.live.bankID == "saxo" && TicketBroker.medirect.bankID == "medirect")
    }

    @Test func connectionKindsDescribeTheirOwnSetup() {
        let saxo = BrokerRegistry.shared.kind(BrokerRegistry.saxo)!, ticket = BrokerRegistry.shared.kind(BrokerRegistry.ticket)!
        #expect(saxo.presetBankID == "saxo" && ticket.presetBankID == nil)
        #expect(saxo.help?.steps.isEmpty == false && saxo.signInRequires == ["appKey"])
        // Every pick-list has a heading from its broker.
        for k in BrokerRegistry.shared.allKinds { for key in k.choices.keys { #expect(k.choiceLabels[key] != nil) } }
    }

    @Test func moneyElsewhereFollowsTheGroupName() throws {
        func load(_ name: String) throws -> AllocationGroup {
            try JSONDecoder().decode(AllocationGroup.self, from: Data(#"{"id":"g","name":"\#(name)","outside":500}"#.utf8))
        }
        #expect(try load("Gold").outsideClass == .gold)
        #expect(try load("Government bonds").outsideClass == .bonds)
        #expect(try load("US shares").outsideClass == .cash)
        #expect(try load("Savings").outsideClass == .cash)
    }

    @Test func editingOneClassKeepsTheSplitAt100() {
        var m = AssetMix.only(.shares)
        m.set(.bonds, to: 40)
        #expect(m == AssetMix(shares: 60, bonds: 40))
        m.set(.gold, to: 20)
        #expect(abs(m.shares - 48) < 1e-9 && abs(m.bonds - 32) < 1e-9 && m.gold == 20)
        var z = AssetMix.only(.cash)
        z.set(.cash, to: 0)
        #expect(z == AssetMix(shares: 100))
    }

    @Test func eodhdFundAllocation() async throws {
        let http = FakeHTTP()
        http.answers = [("fundamentals/VWCE.XETRA", 200, #"{"General":{"Type":"ETF"},"ETF_Data":{"Asset_Allocation":{"Stock US":{"Long_%":"62.1","Short_%":"0","Net_Assets_%":"62.1"},"Stock non-US":{"Long_%":36.4,"Short_%":0,"Net_Assets_%":36.4},"Bond":{"Net_Assets_%":0.2},"Cash":{"Long_%":1.5,"Short_%":0.3,"Net_Assets_%":1.2},"Other":{"Net_Assets_%":0.1},"NotClassified":{"Net_Assets_%":"NA"}}}}"#),
                        ("fundamentals/AAPL.US", 200, #"{"General":{"Type":"Common Stock"}}"#),
                        ("fundamentals/4GLD.XETRA", 200, #"{"General":{"Type":"ETC"},"ETF_Data":{}}"#),
                        ("fundamentals/X.XETRA", 403, "Forbidden")]
        let p = try EODHDProvider(id: "e", settings: ProviderSettings(values: ["apiKey": "k"]), fetch: http.fetcher)
        let i = { (s: String) in Instrument(symbol: s, providerID: "e") }
        let f = try #require(try await p.fundAllocation(for: i("VWCE.XETRA")))
        #expect(abs(f.mix.shares - 98.5) < 1e-9 && abs(f.mix.bonds - 0.2) < 1e-9 && abs(f.mix.cash - 1.2) < 1e-9)
        #expect(abs(f.other - 0.1) < 1e-9 && f.usable && f.source == "EODHD")
        #expect(http.requests[0].url!.absoluteString.contains("filter=General,ETF_Data"))
        #expect(try await p.fundAllocation(for: i("AAPL.US"))?.mix == .only(.shares))
        #expect(try await p.fundAllocation(for: i("4GLD.XETRA")) == nil)
        do { _ = try await p.fundAllocation(for: i("X.XETRA")); Issue.record("expected a refusal") }
        catch ProviderError.notInPlan {} catch { Issue.record("wrong error \(error)") }
        // A plan known to have no fundamentals isn't asked at all.
        let none = try EODHDProvider(id: "e", settings: ProviderSettings(values: ["apiKey": "k", "plan.fundamentals": "no"]), fetch: http.fetcher)
        #expect(!none.offersFundAllocation)
    }

    @Test func planFeedsSayWhetherFundamentalsAreIn() {
        var f = PlanFeatures(keyHash: "x")
        EODHDPlan.applyAccount(["availableDataFeeds": ["EOD Historical Data", "Intraday Data"]], to: &f)
        #expect(f.fundamentals == .no && f.providerValues["plan.fundamentals"] == "no")
        EODHDPlan.applyAccount(["availableDataFeeds": ["Fundamentals Data Feed"]], to: &f)
        #expect(f.fundamentals == .yes)
        EODHDPlan.applyAccount(["availableDataFeeds": ["All-In-One"]], to: &f)
        #expect(f.fundamentals == .yes)
    }

    @Test func mostlyOtherIsNotUsed() {
        let f = FundAllocation.from(["Other": 80, "Stock US": 20], source: "X", date: .now)!
        #expect(!f.usable)
        #expect(FundAllocation.from([:], source: "X", date: .now) == nil)
        #expect(FundAllocation.from(["Cash": -5, "Stock US": 105], source: "X", date: .now)?.mix == AssetMix(shares: 105))
    }
}

@Suite struct FundPageTests {
    func inst(_ symbol: String, type: String, name: String = "") -> Instrument {
        Instrument(symbol: symbol, name: name, exchange: "XETRA", currency: "EUR", type: type, providerID: "p")
    }

    @Test func pages() {
        #expect(FundPage.justETF(isin: "ie00bk5bqt80").absoluteString == "https://www.justetf.com/en/etf-profile.html?isin=IE00BK5BQT80")
        #expect(FundPage.justETFSearch(inst("VWCE.XETRA", type: "ETF")).absoluteString
                == "https://www.justetf.com/en/search.html?search=ETFS&query=VWCE")
        #expect(FundPage.justETFSearch(inst("", type: "ETF", name: "World & More")).absoluteString
                == "https://www.justetf.com/en/search.html?search=ETFS&query=World%20%26%20More")
    }

    @Test func onlyForFunds() {
        #expect(FundPage.applies(to: inst("VWCE.XETRA", type: "ETF")))
        #expect(FundPage.applies(to: inst("4GLD.XETRA", type: "ETC")))
        #expect(!FundPage.applies(to: inst("AAPL.US", type: "Common Stock")))
    }
}

