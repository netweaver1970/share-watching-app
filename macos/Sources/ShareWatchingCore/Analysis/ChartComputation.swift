// SPDX-License-Identifier: Apache-2.0
// What a chart shows, worked out from its bars and settings: the bars as drawn (Heikin Ashi,
// Renko bricks, Kagi lines), every indicator, the triggers and the fills. Shared by the Mac's
// chart and the iPhone's.
import Foundation

public struct ChartComputation: Sendable {
    public var bars: [Bar] = []
    /// What indicators and triggers run on: the raw bars, or the bricks/lines of Renko and Kagi
    /// (they have no time axis, so lines computed on time bars would not line up).
    public var base: [Bar] = []
    /// Kagi: thick (yang) segments.
    public var yang: [Bool] = []
    /// Renko: the box size used.
    public var box: Double?
    public var outputs: [IndicatorOutput] = []
    /// Every indicator, hidden ones too: triggers may use them.
    public var allOutputs: [UUID: IndicatorOutput] = [:]
    public var triggers: [TriggerResult] = []
    public var fills: [FillData] = []

    /// A fill's two series; `pane` is the indicator whose pane it belongs in (nil = price chart).
    public struct FillData: Identifiable, Sendable {
        public var spec: IndicatorSpec
        public var a: [Double?], b: [Double?]
        public var pane: UUID?
        public var id: UUID { spec.id }
    }

    public init() {}

    /// - external: the bars of the market indexes on the chart, by key.
    public init(raw: [Bar], settings s: ChartSettings, external: [String: [Bar]] = [:]) {
        switch s.style {
        case .heikinAshi:
            bars = BarAggregator.heikinAshi(raw); base = raw
        case .renko:
            let r = BarAggregator.renko(raw, box: s.renkoBox ?? 0)
            bars = r.bricks; base = r.bricks; box = r.box
        case .kagi:
            let k = BarAggregator.kagi(raw, percent: s.kagiPercent ?? 4)
            bars = k.lines; base = k.lines; yang = k.yang
        default:
            bars = raw; base = raw
        }
        let all = s.specs.map { IndicatorEngine.compute($0, bars: base, intraday: s.interval.isIntraday && !s.style.timeless, external: external) }
        allOutputs = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        outputs = all.filter(\.spec.visible)
        triggers = s.triggerRules.filter(\.enabled).map { TriggerEngine.evaluate($0, bars: base, outputs: allOutputs) }
        let specs = s.specs
        fills = outputs.compactMap { o in
            guard o.spec.kind == .fill, let f = o.spec.fill else { return nil }
            func paneOf(_ x: TriggerOperand) -> UUID?? {
                guard case .line(let id, _) = x else { return .some(nil) }  // price or value: any pane
                guard let sp = specs.first(where: { $0.id == id }) else { return nil }
                return .some(sp.kind.overlay ? nil : sp.id)
            }
            guard let pa = paneOf(f.a), let pb = paneOf(f.b) else { return nil }
            // Both ends must share a pane; a value goes with either.
            let pane: UUID?
            switch (f.a, f.b) {
            case (.value, _): pane = pb
            case (_, .value): pane = pa
            default:
                guard pa == pb else { return nil }
                pane = pa
            }
            return FillData(spec: o.spec, a: TriggerEngine.values(f.a, bars: base, outputs: allOutputs),
                            b: TriggerEngine.values(f.b, bars: base, outputs: allOutputs), pane: pane)
        }
    }

    public var overlays: [IndicatorOutput] { outputs.filter { $0.spec.kind.overlay } }
    public var panes: [IndicatorOutput] { outputs.filter { !$0.spec.kind.overlay } }
}
