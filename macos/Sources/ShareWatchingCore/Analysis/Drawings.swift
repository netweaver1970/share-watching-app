// SPDX-License-Identifier: Apache-2.0
// Drawings on the price chart: lines and shapes anchored to a time and a price, kept per
// instrument, so they stay put when the chart scrolls, zooms or changes interval.
import Foundation

public enum DrawTool: String, Codable, CaseIterable, Identifiable, Sendable {
    case trendLine = "Trend line"
    case ray = "Ray"
    case extended = "Extended line"
    case horizontal = "Horizontal line"
    case vertical = "Vertical line"
    case rectangle = "Rectangle"
    case fibonacci = "Fibonacci retracement"
    public var id: String { rawValue }
    /// Clicks needed to place it.
    public var points: Int { self == .horizontal || self == .vertical ? 1 : 2 }
    public var systemImage: String {
        switch self {
        case .trendLine: "line.diagonal"
        case .ray: "arrow.up.right"
        case .extended: "arrow.up.left.and.arrow.down.right"
        case .horizontal: "minus"
        case .vertical: "line.3.horizontal.decrease"
        case .rectangle: "rectangle"
        case .fibonacci: "chart.bar.doc.horizontal"
        }
    }
}

public struct DrawingAnchor: Codable, Hashable, Sendable {
    public var time: Date
    public var price: Double
    public init(time: Date, price: Double) {
        self.time = time
        self.price = price
    }
}

public struct Drawing: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var tool: DrawTool
    public var anchors: [DrawingAnchor]
    public var color: String
    public var width: Double
    public var dashed: Bool
    public var visible: Bool
    public var note: String
    public static let fibLevels: [Double] = [0, 0.236, 0.382, 0.5, 0.618, 0.786, 1]

    public init(id: UUID = UUID(), tool: DrawTool, anchors: [DrawingAnchor], color: String = "#007AFF",
                width: Double = 1.5, dashed: Bool = false, visible: Bool = true, note: String = "") {
        self.id = id
        self.tool = tool
        self.anchors = anchors
        self.color = color
        self.width = width
        self.dashed = dashed
        self.visible = visible
        self.note = note
    }

    /// Fibonacci: the price of each level, from the second point (0) to the first (1).
    public var fibPrices: [(level: Double, price: Double)] {
        guard anchors.count == 2 else { return [] }
        let a = anchors[0].price, b = anchors[1].price
        return Self.fibLevels.map { ($0, b + (a - b) * $0) }
    }

    public var title: String {
        let p = anchors.map { $0.price.formatted(.number.precision(.fractionLength(2))) }
        switch tool {
        case .horizontal: return "Level \(p.first ?? "")"
        case .vertical: return "Vertical line, \(anchors.first?.time.formatted(date: .abbreviated, time: .omitted) ?? "")"
        default: return "\(tool.rawValue) \(p.joined(separator: " → "))"
        }
    }

    /// The line's price at x, given the anchors' x positions (for rays and extended lines).
    public static func project(x: Double, x1: Double, y1: Double, x2: Double, y2: Double) -> Double? {
        guard x2 != x1 else { return nil }
        return y1 + (y2 - y1) * (x - x1) / (x2 - x1)
    }
}

public enum ChartPosition {
    /// The bar index for a time: the first bar at or after it, or beyond the last bar by whole
    /// intervals (anchors in the future stay where they were placed).
    public static func index(of t: Date, in bars: [Bar], interval: TimeInterval) -> Int {
        guard let last = bars.last else { return 0 }
        if t > last.time { return bars.count - 1 + Int((t.timeIntervalSince(last.time) / max(interval, 1)).rounded()) }
        var lo = 0, hi = bars.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if bars[mid].time < t { lo = mid + 1 } else { hi = mid }
        }
        return lo
    }

    /// The time for a bar index, extrapolated past the last bar.
    public static func time(of i: Int, in bars: [Bar], interval: TimeInterval) -> Date? {
        guard let last = bars.last else { return nil }
        if bars.indices.contains(i) { return bars[i].time }
        if i < 0 { return bars.first!.time }
        return last.time.addingTimeInterval(Double(i - bars.count + 1) * interval)
    }
}
