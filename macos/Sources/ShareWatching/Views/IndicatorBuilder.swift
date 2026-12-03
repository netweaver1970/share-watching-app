// SPDX-License-Identifier: Apache-2.0
// The no-code indicator builder: a list of the chart's indicators (show/hide, reorder, remove)
// and a form for the selected one. Every change shows on the chart at once.
import ShareWatchingCore
import SwiftUI

struct IndicatorBuilder: View {
    @Environment(AppModel.self) private var model
    @State private var selection: UUID?
    var instrument: Instrument?

    var body: some View {
        @Bindable var model = model
        let specs = model.data.chart.specs
        VStack(alignment: .leading, spacing: 10) {
            Text("Indicators").font(.title3.bold())
            List(selection: $selection) {
                ForEach($model.data.chart.specs) { $spec in
                    HStack(spacing: 8) {
                        Toggle("", isOn: $spec.visible).labelsHidden().toggleStyle(.checkbox)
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
                .onMove { model.data.chart.specs.move(fromOffsets: $0, toOffset: $1) }
                .onDelete { model.data.chart.specs.remove(atOffsets: $0) }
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
            if let i = specs.firstIndex(where: { $0.id == selection }) {
                ScrollView {
                    SpecEditor(spec: $model.data.chart.specs[i], instrument: instrument)
                }
            } else {
                Text(specs.isEmpty ? "No indicators. Add one with +." : "Select an indicator to change its settings.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
        }
        .padding(14)
        .onAppear { if selection == nil { selection = specs.first?.id } }
    }

    func add(_ k: IndicatorKind) {
        // A second average gets another colour and length, so a crossover pair is one click away.
        let palette = ["#FF9500", "#AF52DE", "#007AFF", "#34C759", "#FF2D55", "#5AC8FA"]
        var s = IndicatorSpec(kind: k)
        let same = model.data.chart.specs.filter { $0.kind == k }
        if !same.isEmpty {
            s.color = palette[same.count % palette.count]
            if k == .movingAverage { s.length = same.contains { $0.length == 200 } ? 20 : 200 }
        }
        model.data.chart.specs.append(s)
        selection = s.id
    }

    func duplicate(_ id: UUID) {
        guard let i = model.data.chart.specs.firstIndex(where: { $0.id == id }) else { return }
        var c = model.data.chart.specs[i]
        c.id = UUID()
        c.name = ""
        model.data.chart.specs.insert(c, at: i + 1)
        selection = c.id
    }

    func remove(_ id: UUID) {
        model.data.chart.specs.removeAll { $0.id == id }
        if selection == id { selection = model.data.chart.specs.first?.id }
    }
}

struct SpecEditor: View {
    @Environment(AppModel.self) private var model
    @Binding var spec: IndicatorSpec
    var instrument: Instrument?
    @State private var levelsText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Type", selection: Binding(get: { spec.kind }, set: { k in
                guard k != spec.kind else { return }
                spec = IndicatorSpec(id: spec.id, kind: k, visible: spec.visible, source: spec.source)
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
            HStack {
                ColorPicker("Colour", selection: Binding(get: { Color(hex: spec.color) }, set: { spec.color = $0.hex }), supportsOpacity: false)
                Spacer()
                Text("Width")
                Slider(value: $spec.lineWidth, in: 0.5...4, step: 0.25).frame(width: 90)
            }
            if !spec.kind.overlay {
                HStack {
                    Text("Levels")
                    TextField("e.g. 30, 70", text: $levelsText)
                        .onSubmit { spec.levels = Self.parse(levelsText) }
                        .onChange(of: levelsText) { spec.levels = Self.parse(levelsText) }
                }
                Text("Dashed reference lines in the pane.").font(.caption).foregroundStyle(.secondary)
            }
            if let instrument {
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

    static func text(_ levels: [Double]) -> String { levels.map { $0.formatted() }.joined(separator: ", ") }

    static func parse(_ s: String) -> [Double] {
        s.split(whereSeparator: { $0 == "," || $0 == ";" || $0 == " " })
            .compactMap { Double($0.replacingOccurrences(of: ",", with: ".")) }
    }
}
