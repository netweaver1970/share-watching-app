// SPDX-License-Identifier: Apache-2.0
import Foundation
import Testing
@testable import ShareWatchingCore

@Suite struct ChartNavigationTests {
    let now = Date(timeIntervalSince1970: 1_796_716_800)   // 2026-12-08
    func daysAgo(_ n: Double) -> Date { now.addingTimeInterval(-n * 86_400) }
    func place(_ iv: BarInterval, _ a: Double, _ b: Double) -> ChartPlace {
        ChartPlace(interval: iv, style: .candles, from: daysAgo(a), to: daysAgo(b))
    }

    @Test func backAndForwardLikeABrowser() {
        var h = ChartHistory()
        let a = place(.d1, 300, 0), b = place(.h1, 30, 0), c = place(.m5, 3, 0)
        h.leave(a)                           // a → b
        h.leave(b)                           // b → c
        #expect(h.goBack(from: c) == b)
        #expect(h.goBack(from: b) == a)
        #expect(h.goBack(from: a) == nil)
        #expect(h.goForward(from: a) == b)
        // Going somewhere new from b drops what was ahead.
        h.leave(b)
        #expect(h.forward.isEmpty)
        // Back from a chart without dates (Renko): nothing kept to come forward to.
        var r = ChartHistory()
        r.leave(a)
        #expect(r.goBack(from: nil) == a)
        #expect(r.forward.isEmpty)
    }

    @Test func historyIsBounded() {
        var h = ChartHistory()
        for i in 0..<80 { h.leave(place(.d1, Double(i + 10), Double(i))) }
        #expect(h.back.count == ChartHistory.limit)
    }

    @Test func finestIntervalThatHoldsTheDecline() {
        let all = BarInterval.allCases
        // Two weeks ago, five days long: 30-minute bars still reach back, 15 minutes too
        // (14 days of history is not enough with the margin): 30m.
        let recent = ChartFocus.padded(daysAgo(12), daysAgo(7))
        #expect(ChartFocus.interval(for: recent, now: now, available: all) == .m30)
        // Three months ago: 4-hour bars.
        #expect(ChartFocus.interval(for: ChartFocus.padded(daysAgo(120), daysAgo(90)), now: now, available: all) == .h4)
        // Years ago: daily; a decade-long one: weekly.
        #expect(ChartFocus.interval(for: ChartFocus.padded(daysAgo(2_000), daysAgo(1_700)), now: now, available: all) == .d1)
        #expect(ChartFocus.interval(for: ChartFocus.padded(daysAgo(6_000), daysAgo(1_000)), now: now, available: all) == .w1)
        // Without intraday prices: daily.
        #expect(ChartFocus.interval(for: recent, now: now, available: [.d1, .w1, .mn1]) == .d1)
    }

    @Test func windowCoversTheDates() {
        let times = (0..<100).map { daysAgo(Double(100 - $0)) }
        let w = ChartFocus.window(times, from: daysAgo(60), to: daysAgo(30))!
        #expect(w.scroll == 40)
        #expect(w.visible == 31)
        // Too few bars: at least 20, kept inside the data.
        let n = ChartFocus.window(times, from: daysAgo(5), to: daysAgo(3))!
        #expect(n.visible == 20)
        #expect(n.scroll + n.visible <= times.count)
    }
}
