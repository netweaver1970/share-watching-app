// SPDX-License-Identifier: Apache-2.0
// Triggers: "A crosses above B" style rules on the chart's price and indicator lines. They mark
// every past bar where they fired, can shade the bars where they hold, and the scorecard shows
// what happened after each signal compared with buying on any day.
import Foundation

public enum TriggerOperand: Codable, Hashable, Sendable {
    case price(PriceSource)
    /// A line of one of the chart's indicators.
    case line(spec: UUID, index: Int)
    case value(Double)
}

public enum TriggerOp: String, Codable, CaseIterable, Identifiable, Sendable {
    case crossesAbove = "crosses above"
    case crossesBelow = "crosses below"
    case isAbove = "is above"
    case isBelow = "is below"
    case isInside = "is between"
    case isOutside = "is outside"
    public var id: String { rawValue }
    public var isCross: Bool { self == .crossesAbove || self == .crossesBelow }
    /// Compares A with a range from B to B2.
    public var isRange: Bool { self == .isInside || self == .isOutside }
}

public enum TriggerMarker: String, Codable, CaseIterable, Identifiable, Sendable {
    case arrowUp = "Arrow up (under the bar)"
    case arrowDown = "Arrow down (over the bar)"
    case dot = "Dot"
    case flag = "Flag"
    public var id: String { rawValue }
    public var systemImage: String {
        switch self {
        case .arrowUp: "arrowtriangle.up.fill"
        case .arrowDown: "arrowtriangle.down.fill"
        case .dot: "circle.fill"
        case .flag: "flag.fill"
        }
    }
}

public struct TriggerRule: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var a: TriggerOperand
    public var op: TriggerOp
    public var b: TriggerOperand
    /// The range's other end, for "is between" / "is outside" (nil in older files).
    public var b2: TriggerOperand?
    public var marker: TriggerMarker
    public var color: String
    /// Shade the bars while the condition holds.
    public var background: Bool

    public init(id: UUID = UUID(), name: String = "", enabled: Bool = true, a: TriggerOperand = .price(.close),
                op: TriggerOp = .crossesAbove, b: TriggerOperand, b2: TriggerOperand? = nil, marker: TriggerMarker = .arrowUp,
                color: String = "#34C759", background: Bool = false) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.a = a
        self.op = op
        self.b = b
        self.b2 = b2
        self.marker = marker
        self.color = color
        self.background = background
    }

    public func operandName(_ o: TriggerOperand, specs: [IndicatorSpec]) -> String {
        switch o {
        case .price(let s): return s == .close ? "Price" : "Price " + s.rawValue.lowercased()
        case .value(let v): return v.formatted(.number.precision(.fractionLength(0...4)))
        case .line(let id, let i):
            guard let s = specs.first(where: { $0.id == id }) else { return "(removed indicator)" }
            let names = s.lineNames
            return names.count > 1 && names.indices.contains(i) ? "\(s.label) \(names[i].lowercased())" : s.label
        }
    }

    public func title(specs: [IndicatorSpec]) -> String {
        guard name.isEmpty else { return name }
        if op.isRange {
            return "\(operandName(a, specs: specs)) \(op.rawValue) \(operandName(b, specs: specs)) and \(operandName(b2 ?? b, specs: specs))"
        }
        return "\(operandName(a, specs: specs)) \(op.rawValue) \(operandName(b, specs: specs))"
    }
}

public struct TriggerResult: Sendable {
    public var rule: TriggerRule
    /// Whether the condition holds on each bar (nil where an operand is not defined yet).
    public var holds: [Bool?]
    /// Bars where it fires: a cross, or the first bar of each run for above/below.
    public var hits: [Int]
}

public enum TriggerEngine {
    public static func values(_ o: TriggerOperand, bars: [Bar], outputs: [UUID: IndicatorOutput]) -> [Double?] {
        switch o {
        case .price(let s): return s.values(bars).map { Optional($0) }
        case .value(let v): return Array(repeating: v, count: bars.count)
        case .line(let id, let i):
            guard let out = outputs[id], out.lines.indices.contains(i) else { return Array(repeating: nil, count: bars.count) }
            return out.lines[i].values
        }
    }

    public static func evaluate(_ r: TriggerRule, bars: [Bar], outputs: [UUID: IndicatorOutput]) -> TriggerResult {
        let a = values(r.a, bars: bars, outputs: outputs), b = values(r.b, bars: bars, outputs: outputs)
        let c = values(r.b2 ?? r.b, bars: bars, outputs: outputs)
        let above = r.op == .crossesAbove || r.op == .isAbove
        var holds = [Bool?](repeating: nil, count: bars.count)
        for i in bars.indices {
            guard i < a.count, i < b.count, let x = a[i], let y = b[i] else { continue }
            if r.op.isRange {
                guard i < c.count, let z = c[i] else { continue }
                let inside = x > min(y, z) && x < max(y, z)
                holds[i] = r.op == .isInside ? inside : !inside
            } else {
                holds[i] = above ? x > y : x < y
            }
        }
        var hits: [Int] = []
        for i in bars.indices.dropFirst() where holds[i] == true {
            switch r.op {
            case .crossesAbove, .crossesBelow:
                // A cross needs both bars defined and the side to change.
                if holds[i - 1] == false { hits.append(i) }
            case .isAbove, .isBelow, .isInside, .isOutside:
                if holds[i - 1] != true { hits.append(i) }
            }
        }
        return TriggerResult(rule: r, holds: holds, hits: hits)
    }

    /// Runs of consecutive bars where the condition holds, as index ranges (for shading).
    public static func runs(_ holds: [Bool?]) -> [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        var start: Int?
        for (i, h) in holds.enumerated() {
            if h == true { if start == nil { start = i } }
            else if let s = start { out.append(s...(i - 1)); start = nil }
        }
        if let s = start { out.append(s...(holds.count - 1)) }
        return out
    }
}

// MARK: - Scorecard

public struct HorizonScore: Sendable, Identifiable {
    public var bars: Int
    public var id: Int { bars }
    /// Signals with a full horizon of data after them.
    public var signals: Int
    public var averageReturn: Double?     // percent
    public var medianReturn: Double?
    public var positiveShare: Double?     // percent of signals followed by a gain
    /// The same measures from every bar ("buying on any day").
    public var baselineAverage: Double?
    public var baselinePositive: Double?
    public var edge: Double? { averageReturn.flatMap { a in baselineAverage.map { a - $0 } } }
}

public struct SignalEvent: Sendable, Identifiable {
    public var index: Int
    public var date: Date
    public var price: Double
    /// Return after each horizon (nil when not enough bars followed yet).
    public var after: [Double?]
    public var id: Int { index }
}

public enum SignalScorecard {
    /// Forward returns from the close of each hit bar over each horizon (in bars), against the
    /// average over all bars with the same horizon.
    public static func score(hits: [Int], bars: [Bar], horizons: [Int]) -> [HorizonScore] {
        horizons.map { h in
            func fwd(_ i: Int) -> Double? {
                guard i + h < bars.count, bars[i].close > 0 else { return nil }
                return (bars[i + h].close / bars[i].close - 1) * 100
            }
            let r = hits.compactMap(fwd).sorted()
            let base = bars.indices.compactMap(fwd)
            func avg(_ x: [Double]) -> Double? { x.isEmpty ? nil : x.reduce(0, +) / Double(x.count) }
            func pos(_ x: [Double]) -> Double? { x.isEmpty ? nil : Double(x.filter { $0 > 0 }.count) / Double(x.count) * 100 }
            return HorizonScore(bars: h, signals: r.count, averageReturn: avg(r),
                                medianReturn: r.isEmpty ? nil : (r.count % 2 == 1 ? r[r.count / 2] : (r[r.count / 2 - 1] + r[r.count / 2]) / 2),
                                positiveShare: pos(r), baselineAverage: avg(base), baselinePositive: pos(base))
        }
    }

    public static func events(hits: [Int], bars: [Bar], horizons: [Int]) -> [SignalEvent] {
        hits.map { i in
            SignalEvent(index: i, date: bars[i].time, price: bars[i].close, after: horizons.map { h in
                i + h < bars.count && bars[i].close > 0 ? (bars[i + h].close / bars[i].close - 1) * 100 : nil
            })
        }
    }
}

extension IndicatorAlert {
    /// The live-alert form of a trigger, for one instrument. nil when an operand can't be expressed
    /// (a price other than the close, or an indicator that is gone).
    public init?(trigger r: TriggerRule, specs: [IndicatorSpec]) {
        func spec(_ o: TriggerOperand) -> IndicatorSpec? {
            if case .line(let id, _) = o { return specs.first { $0.id == id } }
            return nil
        }
        guard !r.op.isRange, let s = spec(r.a) ?? spec(r.b) else { return nil }
        // Both lines must come from the same indicator: an alert holds one copy of its settings.
        if let sa = spec(r.a), let sb = spec(r.b), sa.id != sb.id { return nil }
        let above = r.op == .crossesAbove || r.op == .isAbove
        let subject: Subject
        switch r.a {
        case .price(.close): subject = .price
        case .line(_, let i): subject = .line(i)
        default: return nil
        }
        let target: Target
        switch r.b {
        case .price(.close): target = .price
        case .line(_, let i): target = .line(i)
        case .value(let v): target = .value(v)
        default: return nil
        }
        self.init(spec: s, subject: subject, above: above, target: target)
    }
}

extension TriggerOperand {
    /// The indicator this operand reads, if any.
    public var specID: UUID? { if case .line(let id, _) = self { id } else { nil } }
}

extension TriggerRule {
    /// The indicators the rule reads.
    public var specIDs: Set<UUID> { Set([a.specID, b.specID, b2?.specID].compactMap { $0 }) }
    /// True when the rule reads an indicator that is no longer on the chart, or a line it no
    /// longer has (its type changed): the rule can't fire.
    public func isBroken(specs: [IndicatorSpec]) -> Bool {
        [a, b, b2].contains { o in
            guard case .line(let id, let i)? = o else { return false }
            guard let s = specs.first(where: { $0.id == id }) else { return true }
            return !s.lineNames.indices.contains(i)
        }
    }
}

extension ChartSettings {
    /// The triggers and fills that read an indicator (they break when it goes).
    public func dependents(of specID: UUID) -> (rules: [TriggerRule], fills: [IndicatorSpec]) {
        (triggerRules.filter { $0.specIDs.contains(specID) },
         specs.filter { s in s.id != specID && [s.fill?.a.specID, s.fill?.b.specID].contains(specID) })
    }

    /// Removes an indicator together with the triggers and fills that read it.
    public mutating func removeSpec(_ id: UUID) {
        let d = dependents(of: id)
        let rules = Set(d.rules.map(\.id)), fills = Set(d.fills.map(\.id))
        triggerRules.removeAll { rules.contains($0.id) }
        specs.removeAll { $0.id == id || fills.contains($0.id) }
    }
}
