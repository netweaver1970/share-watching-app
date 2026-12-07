// SPDX-License-Identifier: Apache-2.0
// The no-code indicator builder: a list of the chart's indicators (show/hide, reorder, remove)
// and a form for the selected one. Every change shows on the chart at once.
import ShareWatchingCore
import SwiftUI

struct IndicatorBuilder: View {
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?
    /// An indicator that triggers or fills read, waiting for the user to confirm its removal.
    @State private var removing: [UUID] = []
    @Binding var chart: ChartSettings
    var instrument: Instrument?

    var body: some View {
        @Bindable var model = model
        let specs = chart.specs
        VStack(alignment: .leading, spacing: 10) {
            Text("Indicators").font(.title3.bold())
            List(selection: $selection) {
                ForEach(chart.specs) { spec in
                    let specB = $chart.specs.element(spec.id, fallback: spec)
                    HStack(spacing: 8) {
                        Toggle("", isOn: specB.visible).labelsHidden().toggleStyle(.checkbox)
                        RoundedRectangle(cornerRadius: 2).fill(Color(hex: spec.color)).frame(width: 12, height: 12)
                        Text(spec.label).lineLimit(1)
                        Spacer()
                        Text(spec.kind.overlay ? "on price" : "own pane").font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(spec.id)
                    .contextMenu {
                        Button("Duplicate") { duplicate(spec.id) }
                        Button("Remove", role: .destructive) { remove(spec.id) }
                    }
                }
                .onMove { chart.specs.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { offsets in remove(offsets.map { chart.specs[$0].id }) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 120, idealHeight: 170, maxHeight: 220)

            HStack {
                Menu {
                    ForEach(IndicatorKind.allCases) { k in Button(k.rawValue) { add(k) } }
                } label: { Label("Add", systemImage: "plus") }
                    .fixedSize()
                Button { if let s = selection { duplicate(s) } } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                    .disabled(selection == nil)
                Button { if let s = selection { remove(s) } } label: { Label("Remove", systemImage: "minus") }
                    .disabled(selection == nil)
            }
            .labelStyle(.iconOnly)
            .controlSize(.small)

            Divider()
            if let s = specs.first(where: { $0.id == selection }) {
                ScrollView {
                    SpecEditor(spec: $chart.specs.element(s.id, fallback: s), allSpecs: chart.specs, instrument: instrument)
                }
            } else {
                Text(specs.isEmpty ? "No indicators. Add one with +." : "Select an indicator to change its settings.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(14)
        .onAppear { if selection == nil { selection = specs.first?.id } }
        .confirmationDialog(removingTitle, isPresented: Binding(get: { !removing.isEmpty }, set: { if !$0 { removing = [] } })) {
            Button("Remove Them All", role: .destructive) {
                removing.forEach(removeNow)
                removing = []
            }
        } message: { Text(removingMessage) }
    }

    var removingTitle: String {
        let names = removing.compactMap { id in chart.specs.first { $0.id == id }?.label }
        return names.count == 1 ? "Remove \(names[0])?" : "Remove \(names.count) indicators?"
    }

    var removingMessage: String {
        var rules: [TriggerRule] = [], fills: [IndicatorSpec] = []
        for id in removing {
            let d = chart.dependents(of: id)
            rules += d.rules.filter { r in !rules.contains { $0.id == r.id } }
            fills += d.fills.filter { f in !fills.contains { $0.id == f.id } && !removing.contains(f.id) }
        }
        guard !rules.isEmpty || !fills.isEmpty else { return "" }
        let d = (rules: rules, fills: fills)
        let names = d.rules.map { "trigger \u{201C}\($0.title(specs: chart.specs))\u{201D}" } + d.fills.map { "fill \u{201C}\($0.label)\u{201D}" }
        let one = removing.count == 1
        return (one ? "It is used by " : "They are used by ") + names.joined(separator: ", ")
            + ". They can't work without \(one ? "it" : "them") and are removed too."
    }

    func add(_ k: IndicatorKind) {
        // A second average gets another colour and length, so a crossover pair is one click away.
        let palette = ["#FF9500", "#AF52DE", "#007AFF", "#34C759", "#FF2D55", "#5AC8FA"]
        var s = IndicatorSpec(kind: k)
        if k == .fill {
            // Between the first two lines on the price chart, or the price and the first one.
            let lines = chart.specs.filter { $0.kind.overlay && !$0.lineNames.isEmpty }
            let a: TriggerOperand = lines.count > 1 ? .line(spec: lines[0].id, index: 0) : .price(.close)
            let b: TriggerOperand = lines.count > 1 ? .line(spec: lines[1].id, index: 0) : lines.first.map { .line(spec: $0.id, index: 0) } ?? .value(0)
            s.fill = FillSpec(a: a, b: b)
        }
        let same = chart.specs.filter { $0.kind == k }
        if !same.isEmpty {
            s.color = palette[same.count % palette.count]
            if k == .movingAverage { s.length = same.contains { $0.length == 200 } ? 20 : 200 }
        }
        if k == .marketIndex {
            // The S&P 500 first, then the broad European and the Nasdaq indexes not yet on the chart.
            let used = Set(same.compactMap(\.index))
            s.index = ["sp500", "stoxx600", "nasdaq100", "stoxx50", "dax", "cac40"].first { !used.contains($0) } ?? "sp500"
        }
        chart.specs.append(s)
        selection = s.id
    }

    func duplicate(_ id: UUID) {
        guard let i = chart.specs.firstIndex(where: { $0.id == id }) else { return }
        var c = chart.specs[i]
        c.id = UUID()
        c.name = ""
        chart.specs.insert(c, at: i + 1)
        selection = c.id
    }

    /// Removes an indicator; when triggers or fills read it, asks first and removes them too.
    func remove(_ id: UUID) { remove([id]) }

    /// Removes indicators; when triggers or fills read any of them, asks once for them all.
    func remove(_ ids: [UUID]) {
        let ask = ids.filter { let d = chart.dependents(of: $0); return !d.rules.isEmpty || !d.fills.isEmpty }
        ids.filter { !ask.contains($0) }.forEach(removeNow)
        if !ask.isEmpty { removing = ask }
    }

    func removeNow(_ id: UUID) {
        chart.removeSpec(id)
        if selection.map({ s in !chart.specs.contains { $0.id == s } }) ?? true { selection = chart.specs.first?.id }
    }
}

/// The index of a market-index indicator: one from the list, or a symbol you type.
private struct IndexRows: View {
    @Binding var spec: IndicatorSpec
    @State private var typed = ""

    var isCustom: Bool { spec.index?.hasPrefix(MarketIndex.custom) == true }

    var body: some View {
        Picker("Index", selection: Binding(get: { isCustom ? "other" : (spec.index ?? "sp500") },
                                           set: { v in
                                               if v == "other" {
                                                   spec.index = MarketIndex.custom + (typed.isEmpty ? "GSPC.INDX" : typed)
                                               } else { spec.index = v }
                                           })) {
            ForEach(MarketIndex.regions, id: \.self) { r in
                Section(r) { ForEach(MarketIndex.all.filter { $0.region == r }) { Text($0.name).tag($0.id) } }
            }
            Divider()
            Text("Other symbol…").tag("other")
        }
        if isCustom {
            TextField("Symbol", text: $typed, prompt: Text("EODHD symbol, e.g. GSPC.INDX"))
                .onSubmit { if !typed.isEmpty { spec.index = MarketIndex.custom + typed.uppercased() } }
                .onAppear { typed = String(spec.index?.dropFirst(MarketIndex.custom.count) ?? "") }
        }
        Text("With Saxo prices set up, the index comes from Saxo, or from Saxo's CFD that follows it when Saxo has no index prices (no daily limit, intraday too); else from EODHD: one call a day for daily bars, intraday only with a plan that includes it. The legend says which.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct SpecEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var spec: IndicatorSpec
    /// The chart's indicators (a fill picks its lines from them).
    var allSpecs: [IndicatorSpec] = []
    var instrument: Instrument?
    @State private var levelsText = ""

    /// The plan has no intraday prices: per-day indicators (session opens, daily VWAP) are locked.
    var noIntraday: Bool { instrument.map { model.intradayLockNote($0) != nil } ?? false }

    var indexRows: some View { IndexRows(spec: $spec) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Type", selection: Binding(get: { spec.kind }, set: { k in
                guard k != spec.kind else { return }
                spec = IndicatorSpec(id: spec.id, kind: k, visible: spec.visible, source: spec.source)
                if k == .marketIndex { spec.index = "sp500" }
                levelsText = Self.text(spec.levels)
            })) {
                ForEach(IndicatorKind.allCases) { Text($0.rawValue).tag($0) }
            }
            Text(spec.kind.about).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            TextField("Name", text: $spec.name, prompt: Text(IndicatorSpec(kind: spec.kind, source: spec.source, maType: spec.maType,
                                                                          length: spec.length, length2: spec.length2, length3: spec.length3,
                                                                          multiplier: spec.multiplier, smoothing: spec.smoothing).label))
            if spec.usesMAType {
                Picker(spec.kind == .bollinger ? "Middle line" : "Average", selection: $spec.maType) {
                    ForEach(MAType.allCases) { Text($0.rawValue).tag($0) }
                }
            }
            if spec.usesSource {
                Picker("Of", selection: $spec.source) { ForEach(PriceSource.allCases) { Text($0.rawValue).tag($0) } }
            }
            ForEach(Array(spec.lengthNames.enumerated()), id: \.offset) { k, name in
                lengthRow(name, k == 0 ? $spec.length : k == 1 ? $spec.length2 : $spec.length3)
            }
            if spec.usesAnchor {
                Picker("Restarts each", selection: $spec.anchor) {
                    if spec.kind == .vwap { Text("Automatic (day intraday, else all history)").tag(PeriodAnchor?.none) }
                    ForEach(PeriodAnchor.allCases.filter { spec.kind == .vwap || $0 != .all }) {
                        Text($0.rawValue).tag(Optional($0)).disabled($0 == .day && noIntraday)
                    }
                }
                if noIntraday {
                    Label("Daily restarts need intraday prices, which your plan doesn't include.", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if spec.kind == .marketIndex { indexRows }
            if spec.kind == .vwap {
                HStack {
                    Text("Bands (σ)")
                    Spacer()
                    TextField("", value: Binding(get: { spec.bands ?? 0 }, set: { spec.bands = $0 > 0 ? $0 : nil }), format: .number)
                        .frame(width: 60).multilineTextAlignment(.trailing)
                    Stepper("", value: Binding(get: { spec.bands ?? 0 }, set: { spec.bands = $0 > 0 ? $0 : nil }), in: 0...4, step: 0.5).labelsHidden()
                }
                Text("0 = no bands. Bands are volume-weighted standard deviations from the VWAP.").font(.caption).foregroundStyle(.secondary)
            }
            if spec.kind == .fill {
                let others = allSpecs.filter { $0.id != spec.id }
                let f = Binding(get: { spec.fill ?? FillSpec(a: .price(.close), b: .value(0)) }, set: { spec.fill = $0 })
                OperandPicker(title: "Between", operand: f.a, specs: others)
                OperandPicker(title: "And", operand: f.b, specs: others)
                HStack {
                    ColorPicker("Above", selection: Binding(get: { Color(hex: f.wrappedValue.aboveColor) }, set: { f.wrappedValue.aboveColor = $0.hex }), supportsOpacity: false)
                    ColorPicker("Below", selection: Binding(get: { Color(hex: f.wrappedValue.belowColor) }, set: { f.wrappedValue.belowColor = $0.hex }), supportsOpacity: false)
                    Spacer()
                    Slider(value: f.opacity, in: 0.05...0.6).frame(width: 80)
                }
                Text("Both must be on the price chart, or in the same indicator pane (a value goes with either).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if spec.kind == .bollinger {
                HStack {
                    Text("Band width (σ)")
                    Spacer()
                    TextField("", value: $spec.multiplier, format: .number).frame(width: 60).multilineTextAlignment(.trailing)
                    Stepper("", value: $spec.multiplier, in: 0.5...5, step: 0.5).labelsHidden()
                }
            }
            if spec.usesSmoothing {
                HStack {
                    Text("Smooth with an average of")
                    Spacer()
                    TextField("", value: $spec.smoothing, format: .number).frame(width: 50).multilineTextAlignment(.trailing)
                    Stepper("", value: $spec.smoothing, in: 0...200).labelsHidden()
                }
                Text("0 = off: shows the plain line.").font(.caption).foregroundStyle(.secondary)
            }
            if spec.kind != .fill {
            HStack {
                ColorPicker("Colour", selection: Binding(get: { Color(hex: spec.color) }, set: { spec.color = $0.hex }), supportsOpacity: false)
                Spacer()
                Text("Width")
                Slider(value: $spec.lineWidth, in: 0.5...4, step: 0.25).frame(width: 90)
            }
            }
            if !spec.kind.overlay {
                HStack {
                    Text("Levels")
                    TextField("e.g. 30, 70 or 30,5; 70", text: $levelsText)
                        .onSubmit { spec.levels = Self.parse(levelsText) }
                        .onChange(of: levelsText) { spec.levels = Self.parse(levelsText) }
                }
                Text("Dashed reference lines in the pane.").font(.caption).foregroundStyle(.secondary)
            }
            if let instrument, !spec.lineNames.isEmpty, spec.kind != .marketIndex {
                Divider()
                Button {
                    model.editingAlert = AlertRule(instrument: instrument, condition: .indicator(IndicatorAlert.suggested(for: spec)))
                } label: { Label("Alert on \(spec.label)…", systemImage: "bell.badge") }
                    .help("Get a notification when a line of this indicator crosses a level, the price or another line")
            }
        }
        .onAppear { levelsText = Self.text(spec.levels) }
        .onChange(of: spec.id) { levelsText = Self.text(spec.levels) }
    }

    func lengthRow(_ name: String, _ v: Binding<Int>) -> some View {
        HStack {
            Text(name)
            Spacer()
            TextField("", value: v, format: .number).frame(width: 60).multilineTextAlignment(.trailing)
            Stepper("", value: v, in: 1...1_000).labelsHidden()
        }
    }

    /// Levels as "30.5, 70": a point for decimals whatever the locale (a comma separates).
    static func text(_ levels: [Double]) -> String {
        levels.map { $0.formatted(.number.grouping(.never).locale(Locale(identifier: "en_US_POSIX"))) }.joined(separator: ", ")
    }

    /// "30.5, 70", or with a decimal comma "30,5; 70" (when there is a semicolon, it separates).
    static func parse(_ s: String) -> [Double] {
        let semis = s.contains(";")
        return s.split(whereSeparator: { semis ? ($0 == ";" || $0 == " ") : ($0 == "," || $0 == " ") })
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")) }
    }
}
