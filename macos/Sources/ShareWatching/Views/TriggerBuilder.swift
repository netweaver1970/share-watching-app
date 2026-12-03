// SPDX-License-Identifier: Apache-2.0
// Triggers in the chart's side panel: ready-made rules for beginners or your own "A crosses B",
// markers on the chart, and a scorecard that compares what followed each signal with buying on
// any day.
import ShareWatchingCore
import SwiftUI

struct TriggerBuilder: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument
    @Binding var chart: ChartSettings
    let bars: [Bar]
    let outputs: [UUID: IndicatorOutput]
    let interval: BarInterval
    @State private var selection: UUID?

    var specs: [IndicatorSpec] { chart.specs }

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Text("Triggers").font(.title3.bold())
            List(selection: $selection) {
                ForEach(chart.triggerRules) { rule in
                    let ruleB = $chart.triggerRules.element(rule.id, fallback: rule)
                    HStack(spacing: 8) {
                        Toggle("", isOn: ruleB.enabled).labelsHidden().toggleStyle(.checkbox)
                        Image(systemName: rule.marker.systemImage).foregroundStyle(Color(hex: rule.color)).font(.caption)
                        Text(rule.title(specs: specs)).lineLimit(1)
                        if rule.isBroken(specs: specs) {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                                .help("Reads an indicator, or an indicator line, that is no longer on this chart: it can't fire")
                        }
                    }
                    .tag(rule.id)
                }
                .onMove { chart.triggerRules.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { chart.triggerRules.remove(atOffsets: $0) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 90, idealHeight: 130, maxHeight: 180)

            HStack {
                Menu {
                    Section("Ready-made") {
                        Button("Price crosses above its 200-day average") { preset(.aboveAverage) }
                        Button("Price crosses below its 200-day average") { preset(.belowAverage) }
                        Button("Golden cross: 50-day average crosses above the 200-day") { preset(.goldenCross) }
                        Button("RSI falls below 30 (oversold)") { preset(.rsiOversold) }
                        Button("MACD crosses above its signal line") { preset(.macdCross) }
                        Button("10% or more below the 1-year high") { preset(.dip) }
                    }
                    Button("Your own rule") { preset(.custom) }
                } label: { Label("Add", systemImage: "plus") }
                    .fixedSize()
                Button { duplicate() } label: { Label("Duplicate", systemImage: "plus.square.on.square") }.disabled(selection == nil)
                Button { remove() } label: { Label("Remove", systemImage: "minus") }.disabled(selection == nil)
            }
            .labelStyle(.iconOnly).controlSize(.small)

            Divider()
            if let r = chart.triggerRules.first(where: { $0.id == selection }) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        TriggerEditor(rule: $chart.triggerRules.element(r.id, fallback: r), specs: specs)
                        Divider()
                        Scorecard(rule: r, instrument: instrument, bars: bars,
                                  outputs: outputs, interval: interval, specs: specs)
                    }
                }
            } else {
                Text(chart.triggerRules.isEmpty
                     ? "No triggers yet. Add a ready-made one with + to see where it fired on this chart and what happened after."
                     : "Select a trigger to change it and see its scorecard.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            }
        }
        .padding(14)
        .onAppear { if selection == nil { selection = chart.triggerRules.first?.id } }
    }

    enum Preset { case aboveAverage, belowAverage, goldenCross, rsiOversold, macdCross, dip, custom }

    /// The chart's indicator matching `match`, or a new one (added to the chart, visible).
    func ensure(_ match: (IndicatorSpec) -> Bool, _ make: () -> IndicatorSpec) -> IndicatorSpec {
        if let s = chart.specs.first(where: match) {
            if let i = chart.specs.firstIndex(where: { $0.id == s.id }) { chart.specs[i].visible = true }
            return s
        }
        let s = make()
        chart.specs.append(s)
        return s
    }

    func sma(_ n: Int, _ color: String) -> IndicatorSpec {
        ensure({ $0.kind == .movingAverage && $0.maType == .sma && $0.length == n && $0.source == .close }) {
            IndicatorSpec(kind: .movingAverage, maType: .sma, length: n, color: color)
        }
    }

    func preset(_ p: Preset) {
        let r: TriggerRule
        switch p {
        case .aboveAverage:
            r = TriggerRule(a: .price(.close), op: .crossesAbove, b: .line(spec: sma(200, "#FF2D55").id, index: 0), marker: .arrowUp, color: "#34C759")
        case .belowAverage:
            r = TriggerRule(a: .price(.close), op: .crossesBelow, b: .line(spec: sma(200, "#FF2D55").id, index: 0), marker: .arrowDown, color: "#FF3B30")
        case .goldenCross:
            let fast = sma(50, "#FF9500"), slow = sma(200, "#FF2D55")
            r = TriggerRule(name: "Golden cross (50 over 200)", a: .line(spec: fast.id, index: 0), op: .crossesAbove,
                            b: .line(spec: slow.id, index: 0), marker: .flag, color: "#FFCC00")
        case .rsiOversold:
            let rsi = ensure({ $0.kind == .rsi && $0.length == 14 }) { IndicatorSpec(kind: .rsi) }
            r = TriggerRule(a: .line(spec: rsi.id, index: 0), op: .crossesBelow, b: .value(30), marker: .arrowUp, color: "#5856D6", background: true)
        case .macdCross:
            let m = ensure({ $0.kind == .macd }) { IndicatorSpec(kind: .macd) }
            r = TriggerRule(a: .line(spec: m.id, index: 0), op: .crossesAbove, b: .line(spec: m.id, index: 1), marker: .dot, color: "#007AFF")
        case .dip:
            let fh = ensure({ $0.kind == .fromHigh && $0.length == 252 }) { IndicatorSpec(kind: .fromHigh) }
            r = TriggerRule(name: "10% dip from the 1-year high", a: .line(spec: fh.id, index: 0), op: .crossesBelow, b: .value(-10),
                            marker: .arrowUp, color: "#FF9500", background: true)
        case .custom:
            r = TriggerRule(a: .price(.close), op: .crossesAbove, b: .value((bars.last?.close ?? 100).rounded()))
        }
        chart.triggerRules.append(r)
        selection = r.id
    }

    func duplicate() {
        guard let i = chart.triggerRules.firstIndex(where: { $0.id == selection }) else { return }
        var c = chart.triggerRules[i]
        c.id = UUID()
        chart.triggerRules.insert(c, at: i + 1)
        selection = c.id
    }

    func remove() {
        chart.triggerRules.removeAll { $0.id == selection }
        selection = chart.triggerRules.first?.id
    }
}

struct TriggerEditor: View {
    @Binding var rule: TriggerRule
    let specs: [IndicatorSpec]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Name", text: $rule.name, prompt: Text(TriggerRule(a: rule.a, op: rule.op, b: rule.b, b2: rule.b2).title(specs: specs)))
            OperandPicker(title: "When", operand: $rule.a, specs: specs, allowValue: false)
            Picker("", selection: $rule.op) { ForEach(TriggerOp.allCases) { Text($0.rawValue).tag($0) } }
                .labelsHidden()
            OperandPicker(title: rule.op.isRange ? "From" : "Than", operand: $rule.b, specs: specs)
            if rule.op.isRange {
                OperandPicker(title: "To", operand: Binding(get: { rule.b2 ?? .value(0) }, set: { rule.b2 = $0 }), specs: specs)
            }
            if rule.op.isCross == false {
                Text("Marks the first bar of each stretch where it holds.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Marker", selection: $rule.marker) {
                ForEach(TriggerMarker.allCases) { m in Label(m.rawValue, systemImage: m.systemImage).tag(m) }
            }
            HStack {
                ColorPicker("Colour", selection: Binding(get: { Color(hex: rule.color) }, set: { rule.color = $0.hex }), supportsOpacity: false)
                Spacer()
                Toggle("Shade while it holds", isOn: $rule.background)
            }
        }
    }
}

struct Scorecard: View {
    @Environment(AppModel.self) private var model
    let rule: TriggerRule
    let instrument: Instrument
    let bars: [Bar]
    let outputs: [UUID: IndicatorOutput]
    let interval: BarInterval
    let specs: [IndicatorSpec]

    var horizons: [(bars: Int, label: String)] {
        switch interval {
        case .d1: [(21, "1 month"), (63, "3 months"), (126, "6 months"), (252, "1 year")]
        case .w1: [(4, "1 month"), (13, "3 months"), (26, "6 months"), (52, "1 year")]
        case .mn1: [(1, "1 month"), (3, "3 months"), (6, "6 months"), (12, "1 year")]
        default: [(5, "5 bars"), (20, "20 bars"), (60, "60 bars"), (120, "120 bars")]
        }
    }

    var body: some View {
        let result = TriggerEngine.evaluate(rule, bars: bars, outputs: outputs)
        let hs = horizons
        let scores = SignalScorecard.score(hits: result.hits, bars: bars, horizons: hs.map(\.bars))
        let events = SignalScorecard.events(hits: result.hits, bars: bars, horizons: hs.map(\.bars))
        VStack(alignment: .leading, spacing: 8) {
            Text("Scorecard for \(instrument.symbol)").font(.headline)
            if let f = bars.first {
                Text("\(result.hits.count) signal\(result.hits.count == 1 ? "" : "s") since \(f.time.formatted(date: .abbreviated, time: .omitted)) on this chart's bars.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Grid(alignment: .trailing, horizontalSpacing: 10, verticalSpacing: 4) {
                GridRow {
                    Text("After").gridColumnAlignment(.leading)
                    Text("Signals"); Text("Avg"); Text("Any day"); Text("Gain %")
                }
                .font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(Array(zip(hs, scores)), id: \.1.id) { h, s in
                    GridRow {
                        Text(h.label).gridColumnAlignment(.leading)
                        Text("\(s.signals)")
                        Text(s.averageReturn.map(Fmt.percent) ?? "—").foregroundStyle(Fmt.color(s.edge))
                        Text(s.baselineAverage.map(Fmt.percent) ?? "—").foregroundStyle(.secondary)
                        Text(s.positiveShare.map { "\(Int($0.rounded()))% vs \(Int((s.baselinePositive ?? 0).rounded()))%" } ?? "—")
                    }
                    .monospacedDigit().font(.callout)
                }
            }
            Text(verdict(scores)).font(.callout).fixedSize(horizontal: false, vertical: true)
            Text("\"Any day\" is the average result from every bar: what buying without the signal gave. A signal only helps if it beats that clearly, over many signals and on other ETFs too. Results are on past data and may just fit it.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            if !events.isEmpty {
                Text("Latest signals").font(.headline).padding(.top, 4)
                ForEach(events.suffix(8).reversed()) { e in
                    HStack {
                        Text(e.date.formatted(date: .abbreviated, time: .omitted)).frame(width: 96, alignment: .leading)
                        Text(Fmt.price(e.price)).frame(width: 64, alignment: .trailing)
                        Spacer()
                        ForEach(Array(e.after.prefix(2).enumerated()), id: \.offset) { k, v in
                            Text(v.map(Fmt.percent) ?? "—").foregroundStyle(Fmt.color(v)).frame(width: 62, alignment: .trailing)
                                .help("After \(hs[k].label)")
                        }
                    }
                    .font(.caption.monospacedDigit())
                }
                Text("Columns: result after \(hs[0].label) and \(hs[1].label).").font(.caption2).foregroundStyle(.secondary)
            }

            Divider()
            if let c = alertCondition {
                Button {
                    model.editingAlert = AlertRule(instrument: instrument, condition: c)
                } label: { Label("Alert me when this happens on \(instrument.symbol)…", systemImage: "bell.badge") }
            } else {
                Text("This rule can't become a live alert (alerts compare the close, or lines of one indicator).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var alertCondition: AlertCondition? {
        if let a = IndicatorAlert(trigger: rule, specs: specs) { return .indicator(a) }
        if !rule.op.isRange, case .price(.close) = rule.a, case .value(let v) = rule.b {
            return rule.op == .crossesAbove || rule.op == .isAbove ? .priceAbove(v) : .priceBelow(v)
        }
        return nil
    }

    func verdict(_ s: [HorizonScore]) -> String {
        let usable = s.filter { $0.signals > 0 && $0.edge != nil }
        let most = usable.map(\.signals).max() ?? 0
        if most == 0 { return "No signal has enough bars after it yet to judge. Load a longer history or a shorter interval." }
        if most < 10 { return "Only \(most) signal\(most == 1 ? "" : "s") with results: far too few to tell luck from a pattern." }
        let edges = usable.map { $0.edge! }
        if edges.allSatisfy({ abs($0) < 1 }) { return "No clear difference from buying on any day." }
        if edges.allSatisfy({ $0 > 0 }) { return "After these signals the price did better than on an average day, at every horizon. Check it on other ETFs and periods before relying on it." }
        if edges.allSatisfy({ $0 < 0 }) { return "After these signals the price did worse than on an average day: waiting for this signal would have cost return." }
        return "Mixed: better at some horizons, worse at others. No consistent edge."
    }
}

/// Chooses the price, a line of one of the chart's indicators, or a typed value.
struct OperandPicker: View {
    let title: String
    @Binding var operand: TriggerOperand
    let specs: [IndicatorSpec]
    var allowValue = true

    /// Operands as picker tags: "p:<source>", "l:<uuid>:<index>", "v".
    func tag(_ o: TriggerOperand) -> String {
        switch o {
        case .price(let s): "p:\(s.rawValue)"
        case .line(let id, let i): "l:\(id.uuidString):\(i)"
        case .value: "v"
        }
    }

    func operand(_ t: String, current: TriggerOperand) -> TriggerOperand {
        let p = t.split(separator: ":", maxSplits: 2).map(String.init)
        switch p.first {
        case "p": return .price(PriceSource(rawValue: p[1]) ?? .close)
        case "l": return .line(spec: UUID(uuidString: p[1]) ?? UUID(), index: Int(p[2]) ?? 0)
        default:
            if case .value = current { return current }
            return .value(0)
        }
    }

    @ViewBuilder func options(allowValue: Bool) -> some View {
        ForEach([PriceSource.close, .high, .low], id: \.self) { s in
            Text(s == .close ? "Price (close)" : "Price " + s.rawValue.lowercased()).tag("p:\(s.rawValue)")
        }
        ForEach(specs) { s in
            ForEach(Array(s.lineNames.enumerated()), id: \.offset) { i, n in
                Text(s.lineNames.count > 1 ? "\(s.label): \(n)" : s.label).tag("l:\(s.id.uuidString):\(i)")
            }
        }
        if allowValue { Text("A value").tag("v") }
    }

    var body: some View {
        Picker(title, selection: Binding(get: { tag(operand) }, set: { operand = self.operand($0, current: operand) })) {
            options(allowValue: allowValue)
        }
        if case .value(let v) = operand {
            TextField("Value", value: Binding(get: { v }, set: { operand = .value($0) }), format: .number)
        }
    }
}
