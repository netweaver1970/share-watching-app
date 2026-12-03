// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

/// Target allocation groups and what-if scenarios.
@Suite struct AllocationTests {
    let groups = [
        AllocationGroup(id: "us", name: "US", target: 50, members: ["SPY"]),
        AllocationGroup(id: "eu", name: "Europe", target: 30, members: ["EU1", "EU2"]),
        AllocationGroup(id: "cash", name: "Cash", target: 20, includesCash: true, outside: 1000),
    ]
    let values = ["SPY": 6000.0, "EU1": 1000, "EU2": 1000]

    func line(_ r: AllocationResult, _ id: String) -> AllocationLine { r.lines.first { $0.id == id }! }
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

    @Test func groupsAddUpMembersCashAndOutside() {
        let r = Allocation.compute(groups: groups, values: values, cash: 1000)
        #expect(near(r.total, 10000))
        #expect(near(line(r, "us").value, 6000) && near(line(r, "us").weight, 60))
        #expect(near(line(r, "eu").value, 2000))
        #expect(near(line(r, "cash").value, 2000))
        #expect(near(line(r, "us").drift, 10) && near(line(r, "us").toTarget, -1000))
        #expect(near(line(r, "eu").toTarget, 1000))
        #expect(!r.lines.contains { $0.id == Allocation.unassignedID })
        // Nothing in the scenario: after = now.
        #expect(r.lines.allSatisfy { near($0.after, $0.value) && near($0.change, 0) })
    }

    @Test func holdingsInNoGroupAndOverlaps() {
        let g = groups + [AllocationGroup(id: "dup", name: "Dup", target: 0, members: ["SPY"])]
        let r = Allocation.compute(groups: g, values: values.merging(["GOLD": 500]) { a, _ in a }, cash: 1000)
        #expect(r.overlaps == ["SPY"])
        #expect(near(line(r, "dup").value, 0))
        #expect(near(line(r, Allocation.unassignedID).value, 500))
        #expect(near(line(r, Allocation.unassignedID).target, 0))
        // Without a cash group the cash gets a line of its own, apart from the ungrouped holdings.
        let noCash = Allocation.compute(groups: Array(groups.prefix(2)), values: values.merging(["GOLD": 500]) { a, _ in a }, cash: 1000)
        #expect(near(line(noCash, Allocation.cashID).value, 1000) && line(noCash, Allocation.cashID).isCash)
        #expect(near(line(noCash, Allocation.unassignedID).value, 500))
    }

    @Test func targetsAreScaled() {
        let g = groups.map { var x = $0; x.target /= 2; return x }
        let r = Allocation.compute(groups: g, values: values, cash: 1000)
        #expect(near(r.targetSum, 50))
        #expect(near(line(r, "us").target, 50))
    }

    @Test func priceMovesAndKeepingCash() {
        let s = AllocationScenario(moves: ["us": -30], newMoney: 500)
        let r = Allocation.compute(groups: groups, values: values, cash: 1000, scenario: s)
        #expect(near(line(r, "us").after, 4200))
        #expect(near(line(r, "cash").after, 2500))
        #expect(near(line(r, "cash").change, 500))
        #expect(near(r.totalAfter, 8700))
        // Money kept as cash is not a trade.
        #expect(near(r.bought, 0) && near(r.sold, 0))
        // Taking out more than the cash line holds.
        let out = Allocation.compute(groups: groups, values: values, cash: 1000, scenario: AllocationScenario(newMoney: -2500))
        #expect(near(line(out, "cash").after, 0) && near(out.shortfall, 500))
    }

    @Test func buyingTowardsTargetsWithoutSelling() {
        // 2000 new: Europe is 1000 short of 30% now; with 12000 in total, US 6000 is the 50% target.
        let r = Allocation.compute(groups: groups, values: values, cash: 1000,
                                   scenario: AllocationScenario(newMoney: 2000, mode: .buyTowardsTargets))
        #expect(near(r.totalAfter, 12000))
        #expect(near(line(r, "us").change, 0))
        #expect(near(line(r, "eu").after, 3600))
        #expect(near(line(r, "cash").after, 2400))
        #expect(near(r.sold, 0))
    }

    @Test func takingMoneyOutFromWhatIsAboveTarget() {
        let r = Allocation.compute(groups: groups, values: values, cash: 1000,
                                   scenario: AllocationScenario(newMoney: -1000, mode: .buyTowardsTargets))
        #expect(near(r.totalAfter, 9000))
        // US is the only line above target at 9000 × 50%: all 1000 comes from it… down to 5000 > 4500.
        #expect(near(line(r, "us").after, 5000))
        #expect(near(r.sold, 1000) && near(r.bought, 0))
    }

    @Test func fullRebalanceWithOtherTargets() {
        let s = AllocationScenario(mode: .rebalance, targets: ["us": 30, "eu": 50])
        let r = Allocation.compute(groups: groups, values: values, cash: 1000, scenario: s)
        #expect(near(r.scenarioTargetSum, 100))
        #expect(near(line(r, "us").after, 3000) && near(line(r, "eu").after, 5000) && near(line(r, "cash").after, 2000))
        #expect(near(r.sold, 3000) && near(r.bought, 3000))
        // The groups' own targets are what "now" is measured against.
        #expect(near(line(r, "us").target, 50) && near(line(r, "us").targetAfter, 30))
    }

    @Test func withoutTargetsTheMoneyStaysCash() {
        let g = groups.map { var x = $0; x.target = 0; return x }
        let r = Allocation.compute(groups: g, values: values, cash: 1000, scenario: AllocationScenario(newMoney: 1000, mode: .rebalance))
        #expect(near(line(r, "cash").after, 3000) && near(line(r, "us").after, 6000))
    }

    @Test func anOverdraftIsLeftAlone() {
        // Cash at −1000: 200 in leaves −800, with nothing missing.
        let r = Allocation.compute(groups: groups, values: values, cash: -1000, scenario: AllocationScenario(newMoney: 200))
        #expect(near(line(r, "cash").after, line(r, "cash").value + 200))
        #expect(near(r.shortfall, 0) && near(r.totalAfter, r.total + 200))
        // The cash group holds 1000 elsewhere − 1000 = 0: taking 100 out is 100 short.
        let out = Allocation.compute(groups: groups, values: values, cash: -1000, scenario: AllocationScenario(newMoney: -100))
        #expect(near(out.shortfall, 100) && near(out.totalAfter, out.total))
    }

    @Test func keepingCashNeverSellsHoldings() {
        // No cash group and no cash: taking 1000 out sells nothing and is 1000 short.
        let g = Array(groups.prefix(2))
        let r = Allocation.compute(groups: g, values: values.merging(["ETF": 5000]) { a, _ in a }, cash: 0,
                                   scenario: AllocationScenario(newMoney: -1000))
        #expect(near(r.shortfall, 1000))
        #expect(near(line(r, Allocation.unassignedID).after, 5000))
        // Buying towards targets: what is sold counts, the cash spent does not.
        let b = Allocation.compute(groups: groups, values: values, cash: 1000, scenario: AllocationScenario(newMoney: 2000, mode: .buyTowardsTargets))
        #expect(near(b.bought, 1600) && near(line(b, "cash").change, 400))
    }

    @Test func duplicateAndReservedIdsDoNotCrash() {
        let g = groups + [AllocationGroup(id: "us", name: "Copy", target: 10), AllocationGroup(id: Allocation.unassignedID, name: "X", target: 5)]
        let r = Allocation.compute(groups: g, values: values, cash: 1000)
        #expect(r.lines.filter { $0.id == "us" }.count == 1)
        #expect(near(r.targetSum, 100))
    }

    @Test func oldFilesAndPartialEntriesDecode() throws {
        let json = #"[{"id":"a","name":"Gold","target":5,"members":["GLD"]},{"id":"b"}]"#
        let g = try JSONDecoder().decode([AllocationGroup].self, from: Data(json.utf8))
        #expect(g[0].outside == 0 && !g[0].includesCash && g[0].members == ["GLD"])
        #expect(g[1].name == "" && g[1].members.isEmpty)
    }
}

/// New money over the groups, then over each group's ETFs.
@Suite struct GroupRebalanceTests {
    func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-6 }

    let groups = [
        AllocationGroup(id: "us", name: "US", target: 30, members: ["SPY"]),
        AllocationGroup(id: "eu", name: "Europe", target: 30, members: ["EU1", "EU2"]),
        AllocationGroup(id: "asia", name: "Asia", target: 20),
        AllocationGroup(id: "cash", name: "Cash", target: 20, includesCash: true, outside: 2000),
    ]

    @Test func moneyGoesToBuyableGroupsThenTheirETFs() {
        // US 3000, Europe 1000 + 0, Asia empty, cash 2000 + 1000.
        let p = Allocation.rebalance(groups: groups, values: ["SPY": 3000, "EU1": 1000], cash: 1000, newCash: 2000)
        let g = Dictionary(uniqueKeysWithValues: p.groups.map { ($0.id, $0) })
        // All the money is invested, in Europe only (US is already above Europe's share relative to target).
        #expect(near(g["us"]!.buy + g["eu"]!.buy, 2000))
        #expect(near(g["eu"]!.buy, 2000) && near(g["us"]!.buy, 0))
        #expect(!g["asia"]!.buyable && !g["cash"]!.buyable && near(g["cash"]!.buy, 0))
        // Within Europe, the empty ETF first: EU2 gets 1500, EU1 500 (both end at 1500).
        let eu = Dictionary(uniqueKeysWithValues: g["eu"]!.members.map { ($0.id, $0) })
        #expect(near(eu["EU2"]!.buy, 1500) && near(eu["EU1"]!.buy, 500))
        // The ETFs share the group's target: 30% of the total, 15% each.
        #expect(near(p.targets["EU1"]!, 15) && near(p.targets["SPY"]!, 30))
        #expect(near(p.lines.map(\.buy).reduce(0, +), 2000))
    }

    @Test func aHoldingInTwoGroupsBelongsToTheFirst() {
        let g = groups + [AllocationGroup(id: "dup", name: "Dup", target: 10, members: ["SPY"])]
        let p = Allocation.rebalance(groups: g, values: ["SPY": 3000, "EU1": 1000], cash: 0, newCash: 500)
        #expect(p.lines.filter { $0.id == "SPY" }.count == 1)
        #expect(!(p.groups.first { $0.id == "dup" }!.buyable))
    }

    @Test func ungroupedHoldingsAndCashAreShownNotBought() {
        let p = Allocation.rebalance(groups: Array(groups.prefix(2)), values: ["SPY": 3000, "EU1": 1000, "X": 500], cash: 300, newCash: 1000)
        #expect(p.groups.contains { $0.id == Allocation.unassignedID && near($0.value, 500) && near($0.buy, 0) })
        #expect(p.groups.contains { $0.id == Allocation.cashID && near($0.value, 300) })
        #expect(near(p.lines.map(\.buy).reduce(0, +), 1000))
    }

    @Test func nothingToBuyWithoutETFsOrMoney() {
        let none = Allocation.rebalance(groups: [groups[2], groups[3]], values: [:], cash: 1000, newCash: 1000)
        #expect(none.lines.isEmpty && none.groups.allSatisfy { $0.buy == 0 })
        let zero = Allocation.rebalance(groups: groups, values: ["SPY": 3000], cash: 0, newCash: 0)
        #expect(zero.lines.allSatisfy { $0.buy == 0 })
    }
}

extension GroupRebalanceTests {
    @Test func etfsWithoutAPriceGetNothing() {
        // EU2 has no price: Europe's money all goes to EU1.
        let p = Allocation.rebalance(groups: groups, values: ["SPY": 3000, "EU1": 1000], cash: 0, newCash: 2000,
                                     canBuy: ["SPY", "EU1"])
        let eu = p.groups.first { $0.id == "eu" }!
        #expect(near(eu.members.first { $0.id == "EU1" }!.buy, eu.buy) && near(eu.buy, 2000))
        // No ETF of the group can be bought: the group isn't bought, the money goes elsewhere.
        let q = Allocation.rebalance(groups: groups, values: ["SPY": 3000, "EU1": 1000], cash: 0, newCash: 2000, canBuy: ["SPY"])
        #expect(!(q.groups.first { $0.id == "eu" }!.buyable))
        #expect(near(q.groups.first { $0.id == "us" }!.buy, 2000))
    }

    @Test func theAdvisorFollowsTheGroups() {
        // US on target, Europe on target between its two ETFs only as a group: no per-ETF trim or pause.
        let hs = [AdvisorHolding(id: "SPY", symbol: "SPY", value: 3000, target: 30),
                  AdvisorHolding(id: "EU1", symbol: "EU1", value: 3000, target: 15),
                  AdvisorHolding(id: "EU2", symbol: "EU2", value: 0, target: 15)]
        var s = AdvisorSnapshot(holdings: hs, minOrder: 100, taxYear: 2026)
        s.groups = [AdvisorGroup(name: "US", value: 3000, weight: 30, target: 30, members: ["SPY"], buyable: true),
                    AdvisorGroup(name: "Europe", value: 3000, weight: 30, target: 30, members: ["EU1", "EU2"], buyable: true),
                    AdvisorGroup(name: "Asia", value: 0, weight: 0, target: 20, members: [], buyable: false),
                    AdvisorGroup(name: "Cash", value: 4000, weight: 40, target: 20, members: [], buyable: false),
                    AdvisorGroup(name: "Not in a group", value: 2000, weight: 20, target: 0, members: [], buyable: false, ungrouped: true)]
        s.groupBuys = ["SPY": 500, "EU2": 500]
        var p = InvestorProfile()
        p.cashToInvest = 1000
        let r = AdvisorRules.suggestions(s, profile: p)
        let buys = r.filter { $0.action == .buy && $0.symbol != nil }
        #expect(Set(buys.compactMap(\.symbol)) == ["SPY", "EU2"])
        #expect(!r.contains { $0.symbol == "EU1" && ($0.action == .hold || $0.action == .sell) })
        #expect(r.contains { $0.title.hasPrefix("Asia is") && $0.reason.contains("no ETF") })
        #expect(r.contains { $0.title.hasPrefix("Cash is") && $0.action == .review })
        #expect(r.contains { $0.title.hasPrefix("Not in a group") && $0.reason.contains("Put it in a group") })
        #expect(s.hasTargets)
    }
}
