// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

/// The acquisition value of units held when the Belgian capital gains tax began.
@Suite struct TaxStartTests {
    let inst = Instrument(symbol: "ETF", currency: "EUR", providerID: "p")
    let other = Instrument(symbol: "NEW", currency: "EUR", providerID: "p")

    func d(_ s: String) -> Date { TimeFormat.date.parse(s)! }
    func t(_ day: String, _ k: Trade.Kind, _ q: Double, _ p: Double, _ i: Instrument? = nil, basis: Double? = nil) -> Trade {
        Trade(date: d(day), kind: k, instrument: i ?? inst, quantity: q, price: p, taxBasis: basis)
    }
    func start(_ v: Double?) -> TaxStart { .belgium { $0.symbol == "ETF" ? v : nil } }
    func taxable(_ trades: [Trade], _ v: Double?, method: CostMethod = .fifo) throws -> [Double] {
        try PortfolioMath.ledger(trades, method: method, taxStart: start(v)).sales.map(\.taxableGain)
    }

    @Test func onlyTheGainSinceTheStartIsTaxed() throws {
        // Bought at 100, worth 150 at the end of 2025, sold at 160: 10 a unit is taxed.
        let g = try taxable([t("2024-03-01", .buy, 10, 100), t("2026-05-01", .sell, 10, 160)], 150)
        #expect(abs(g[0] - 100) < 1e-9)
        // The ordinary gain still counts from the purchase price.
        let l = try PortfolioMath.ledger([t("2024-03-01", .buy, 10, 100), t("2026-05-01", .sell, 10, 160)], method: .fifo, taxStart: start(150))
        #expect(abs(l.sales[0].gain - 600) < 1e-9)
    }

    @Test func aHigherPurchasePriceCountsUntil2030() throws {
        let buy = t("2024-03-01", .buy, 10, 200)
        // Up to 2030: the higher purchase price (200), so a loss.
        #expect(abs(try taxable([buy, t("2030-12-31", .sell, 10, 160)], 150)[0] - -400) < 1e-9)
        // From 2031: only the start value (150).
        #expect(abs(try taxable([buy, t("2031-01-02", .sell, 10, 160)], 150)[0] - 100) < 1e-9)
    }

    @Test func buysFromTheStartOnAndOwnBasisAreLeftAlone() throws {
        let g = try taxable([t("2026-01-02", .buy, 10, 100, other), t("2026-05-01", .sell, 10, 160, other)], 150)
        #expect(abs(g[0] - 600) < 1e-9)
        // A buy with its own tax basis keeps it.
        let h = try taxable([t("2024-03-01", .buy, 10, 100, basis: 120), t("2026-05-01", .sell, 10, 160)], 150)
        #expect(abs(h[0] - 400) < 1e-9)
        // Without a known value the purchase price counts.
        let k = try taxable([t("2024-03-01", .buy, 10, 100), t("2026-05-01", .sell, 10, 160)], nil)
        #expect(abs(k[0] - 600) < 1e-9)
    }

    @Test func splitsAndAverageCost() throws {
        // A 2:1 split after the start halves the start value per unit.
        let s = try taxable([t("2024-03-01", .buy, 10, 100), t("2026-02-01", .split, 2, 0), t("2026-05-01", .sell, 20, 80)], 150)
        #expect(abs(s[0] - 100) < 1e-9)
        // Average cost: 10 at the start value 150 and 10 bought at 200 average to 175.
        let a = try taxable([t("2024-03-01", .buy, 10, 100), t("2026-02-01", .buy, 10, 200), t("2026-05-01", .sell, 20, 210)], 150, method: .average)
        #expect(abs(a[0] - 700) < 1e-9)
    }

    @Test func averageCostKeepsAnOwnBasisInAMergedLot() throws {
        // 10 with their own basis 120 and 10 bought at 180, merged: only the latter take the start value 150.
        let buys = [t("2024-03-01", .buy, 10, 100, basis: 120), t("2025-03-01", .buy, 10, 180)]
        // Up to 2030: 10 × 120 + 10 × max(180, 150) = 3000 for 20 units sold at 200.
        #expect(abs(try taxable(buys + [t("2026-05-01", .sell, 20, 200)], 150, method: .average)[0] - 1000) < 1e-9)
        // From 2031: 10 × 120 + 10 × 150 = 2700.
        #expect(abs(try taxable(buys + [t("2031-05-01", .sell, 20, 200)], 150, method: .average)[0] - 1300) < 1e-9)
        // A partial sale before the start keeps the share of own-basis units.
        let partial = buys + [t("2025-06-01", .sell, 10, 150), t("2026-05-01", .sell, 10, 200)]
        #expect(abs(try taxable(partial, 150, method: .average)[1] - 500) < 1e-9)
    }

    @Test func lotsStillHeldGetTheStartValue() throws {
        // Nothing traded since the start: the open lots still carry the start value.
        let l = try PortfolioMath.ledger([t("2024-03-01", .buy, 10, 100)], method: .fifo, taxStart: start(150))
        let lots = try #require(l.openLots[inst.id])
        #expect(abs(CapitalGainsTax.gain(selling: 10, at: 160, lots: lots, on: d("2026-06-01")) - 100) < 1e-9)
        #expect(abs(CapitalGainsTax.taxFreeUnits(lots: lots, price: 160, headroom: 50, on: d("2026-06-01")) - 5) < 1e-9)
    }
}
