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
    /// The drawings layer it belongs to (nil = the first layer).
    public var layer: UUID?
    public static let fibLevels: [Double] = [0, 0.236, 0.382, 0.5, 0.618, 0.786, 1]

    public init(id: UUID = UUID(), tool: DrawTool, anchors: [DrawingAnchor], color: String = "#007AFF",
                width: Double = 1.5, dashed: Bool = false, visible: Bool = true, note: String = "", layer: UUID? = nil) {
        self.id = id
        self.tool = tool
        self.anchors = anchors
        self.color = color
        self.width = width
        self.dashed = dashed
        self.visible = visible
        self.note = note
        self.layer = layer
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

// MARK: - Layers

/// A drawings layer: a named group of drawings shown, faded, ordered and locked together.
/// Later layers draw on top.
public struct DrawingLayer: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var visible: Bool
    /// 0.1…1.
    public var opacity: Double
    /// A locked layer's drawings can't be changed, moved or removed, and new drawings go elsewhere.
    public var locked: Bool
    /// SF Symbol shown in the list.
    public var icon: String

    public static let defaultID = UUID(uuidString: "00000000-0000-0000-0000-00000000D1A1")!
    public static let icons = ["pencil", "ruler", "flag", "star", "bolt", "target", "chart.line.uptrend.xyaxis", "bookmark"]

    public init(id: UUID = UUID(), name: String, visible: Bool = true, opacity: Double = 1, locked: Bool = false, icon: String = "pencil") {
        self.id = id
        self.name = name
        self.visible = visible
        self.opacity = opacity
        self.locked = locked
        self.icon = icon
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Drawings"
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        opacity = min(1, max(0.1, try c.decodeIfPresent(Double.self, forKey: .opacity) ?? 1))
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "pencil"
    }

    public static var standard: DrawingLayer { DrawingLayer(id: defaultID, name: "Drawings") }
}

public enum DrawingLayers {
    /// The symbol's layers, bottom first; never empty.
    public static func resolve(_ stored: [DrawingLayer]?) -> [DrawingLayer] {
        let l = stored ?? []
        return l.isEmpty ? [.standard] : l
    }

    /// The layer a drawing belongs to (the first layer when its own is gone).
    public static func layer(of d: Drawing, in layers: [DrawingLayer]) -> DrawingLayer {
        layers.first { $0.id == d.layer } ?? layers[0]
    }

    /// What to draw, bottom first: visible drawings of visible layers, in layer order, with the
    /// layer's opacity.
    public static func rendered(_ drawings: [Drawing], layers: [DrawingLayer]) -> [(drawing: Drawing, opacity: Double)] {
        layers.filter(\.visible).flatMap { l in
            drawings.filter { $0.visible && layer(of: $0, in: layers).id == l.id }.map { ($0, l.opacity) }
        }
    }

    public static func isLocked(_ d: Drawing, in layers: [DrawingLayer]) -> Bool { layer(of: d, in: layers).locked }

    /// Where a new drawing goes: the chosen layer unless it is locked, else the top unlocked
    /// layer; nil when every layer is locked.
    public static func target(_ preferred: UUID?, in layers: [DrawingLayer]) -> UUID? {
        if let p = layers.first(where: { $0.id == preferred }), !p.locked { return p.id }
        return layers.last { !$0.locked }?.id
    }

    /// Removes the drawings of unlocked layers (or of one layer), keeping the locked ones.
    public static func removeAll(_ drawings: [Drawing], layers: [DrawingLayer], only: UUID? = nil) -> [Drawing] {
        drawings.filter { d in
            let l = layer(of: d, in: layers)
            return l.locked || (only != nil && l.id != only)
        }
    }
}
