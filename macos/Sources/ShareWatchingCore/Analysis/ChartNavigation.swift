// SPDX-License-Identifier: Apache-2.0
// Where a chart is looking (interval, style and the dates on screen), a browser-like history of
// those places, and the finest interval that can show a period (a past decline and its recovery)
// in full.
import Foundation

public struct ChartPlace: Hashable, Sendable {
    public var interval: BarInterval
    public var style: ChartStyle
    /// The first and last bar on screen.
    public var from: Date
    public var to: Date

    public init(interval: BarInterval, style: ChartStyle, from: Date, to: Date) {
        self.interval = interval
        self.style = style
        self.from = from
        self.to = to
    }
}

/// Back and forward, like a browser: going somewhere new clears what was ahead.
public struct ChartHistory: Equatable, Sendable {
    public private(set) var back: [ChartPlace] = []
    public private(set) var forward: [ChartPlace] = []
    public static let limit = 50

    public init() {}

    /// Remembers `current` before going somewhere else.
    public mutating func leave(_ current: ChartPlace) {
        if back.last != current { back.append(current) }
        if back.count > Self.limit { back.removeFirst(back.count - Self.limit) }
        forward = []
    }

    /// The place to go back to, keeping `current` to come forward again.
    /// (`current` is nil on a chart without dates, Renko or Kagi: nothing to come back to.)
    public mutating func goBack(from current: ChartPlace?) -> ChartPlace? {
        guard let p = back.popLast() else { return nil }
        if let current { forward.append(current) }
        return p
    }

    public mutating func goForward(from current: ChartPlace?) -> ChartPlace? {
        guard let p = forward.popLast() else { return nil }
        if let current { back.append(current) }
        return p
    }
}

public enum ChartFocus {
    /// Most bars a focus shows: more makes the chart slow and the candles too thin to read.
    public static let maxBars = 1_500

    /// The period to show: from a bit before `start` to a bit after `end` (15% of the span on
    /// each side, at least three days).
    public static func padded(_ start: Date, _ end: Date) -> DateInterval {
        let span = max(end.timeIntervalSince(start), 86_400)
        let pad = max(span * 0.15, 3 * 86_400)
        return DateInterval(start: start.addingTimeInterval(-pad), end: end.addingTimeInterval(pad))
    }

    /// The finest interval that has prices back to the start of `period` (each interval loads a
    /// fixed history: a few days of 1-minute bars … decades of daily bars) and shows it in at most
    /// `maxBars` bars (markets trade about a third of the clock on weekdays).
    public static func interval(for period: DateInterval, now: Date, available: [BarInterval]) -> BarInterval? {
        let finestFirst = BarInterval.allCases.filter { available.contains($0) }
        return finestFirst.first { iv in
            guard now.addingTimeInterval(-iv.defaultLookback) <= period.start else { return false }
            let tradingSeconds = iv.isIntraday ? period.duration * 5 / 7 / 3 : period.duration * 5 / 7
            return tradingSeconds / iv.seconds <= Double(maxBars)
        } ?? finestFirst.last
    }

    /// The bars from `from` to `to` (indexes), at least `minimum` of them, within `count`.
    public static func window(_ times: [Date], from: Date, to: Date, minimum: Int = 20) -> (scroll: Int, visible: Int)? {
        guard !times.isEmpty else { return nil }
        let lo = times.firstIndex { $0 >= from } ?? max(0, times.count - minimum)
        let hi = times.lastIndex { $0 <= to } ?? lo
        var visible = max(hi - lo + 1, minimum)
        visible = min(visible, max(times.count, minimum))
        let scroll = max(0, min(lo, times.count - visible))
        return (scroll, visible)
    }
}
