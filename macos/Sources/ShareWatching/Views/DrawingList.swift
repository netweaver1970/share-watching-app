// SPDX-License-Identifier: Apache-2.0
// The symbol's drawings in the chart's side panel, in layers: show or hide, order, fade and lock
// a layer; recolour, name, move or remove a drawing. New drawings go to the selected layer.
import ShareWatchingCore
import SwiftUI

struct DrawingList: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument
    @State private var selection: UUID?

    var layers: Binding<[DrawingLayer]> {
        Binding(get: { DrawingLayers.resolve(model.data.drawingLayers[instrument.id]) },
                set: { model.data.drawingLayers[instrument.id] = $0 == [.standard] ? nil : $0 })
    }

    var list: Binding<[Drawing]> {
        Binding(get: { model.data.drawings[instrument.id] ?? [] },
                set: { model.data.drawings[instrument.id] = $0.isEmpty ? nil : $0 })
    }

    /// A layer by id, safe after removals: SwiftUI may still read a row's binding once the
    /// layer or drawing behind it is gone (a binding by position then reads past the end).
    func layer(_ id: UUID, fallback: DrawingLayer) -> Binding<DrawingLayer> {
        Binding(get: { layers.wrappedValue.first { $0.id == id } ?? fallback },
                set: { v in if let i = layers.wrappedValue.firstIndex(where: { $0.id == id }) { layers.wrappedValue[i] = v } })
    }

    func drawing(_ id: UUID, fallback: Drawing) -> Binding<Drawing> {
        Binding(get: { list.wrappedValue.first { $0.id == id } ?? fallback },
                set: { v in if let i = list.wrappedValue.firstIndex(where: { $0.id == id }) { list.wrappedValue[i] = v } })
    }

    /// The selected layer (new drawings go there).
    var current: DrawingLayer {
        let ls = layers.wrappedValue
        return ls.first { $0.id == model.drawingTarget[instrument.id] } ?? ls.last!
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Drawings").font(.title3.bold())
            layerSection
            Divider()
            drawingSection
            Spacer()
        }
        .padding(14)
        // A selection belongs to the layer it was made in: another layer may be locked.
        .onChange(of: current.id) { selection = nil }
    }

    // MARK: layers

    var layerSection: some View {
        @Bindable var model = model
        let ls = layers.wrappedValue
        let target = Binding<UUID?>(get: { current.id }, set: { if let v = $0 { model.drawingTarget[instrument.id] = v } })
        return VStack(alignment: .leading, spacing: 6) {
            Text("Layers").font(.headline)
            // Top layer first, as it draws on top.
            List(selection: target) {
                ForEach(ls.reversed()) { l in
                    let lb = layer(l.id, fallback: l)
                    HStack(spacing: 6) {
                        Button { lb.wrappedValue.visible.toggle() } label: {
                            Image(systemName: l.visible ? "eye" : "eye.slash").frame(width: 16)
                        }
                        .buttonStyle(.borderless).help(l.visible ? "Hide the layer" : "Show the layer")
                        .accessibilityLabel(l.visible ? "Hide \(l.name)" : "Show \(l.name)")
                        Image(systemName: l.icon).frame(width: 16).foregroundStyle(.secondary)
                        Text(l.name).lineLimit(1).foregroundStyle(l.visible ? .primary : .secondary)
                        Spacer()
                        Text("\(count(l))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        Button { lb.wrappedValue.locked.toggle() } label: {
                            Image(systemName: l.locked ? "lock.fill" : "lock.open").frame(width: 16)
                        }
                        .buttonStyle(.borderless).help(l.locked ? "Unlock the layer" : "Lock the layer: its drawings can't be changed or removed")
                        .accessibilityLabel(l.locked ? "Unlock \(l.name)" : "Lock \(l.name)")
                    }
                    .tag(Optional(l.id))
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 70, idealHeight: 100, maxHeight: 140)
            HStack(spacing: 4) {
                Button { addLayer() } label: { Label("New layer", systemImage: "plus") }.help("New layer")
                Button { removeLayer() } label: { Label("Remove layer", systemImage: "minus") }
                    .help("Remove the layer and its drawings")
                    .disabled(ls.count < 2 || current.locked)
                Button { move(+1) } label: { Label("Up", systemImage: "arrow.up") }.help("Draw this layer higher")
                    .disabled(ls.last?.id == current.id)
                Button { move(-1) } label: { Label("Down", systemImage: "arrow.down") }.help("Draw this layer lower")
                    .disabled(ls.first?.id == current.id)
            }
            .labelStyle(.iconOnly).controlSize(.small)
            do {
                let l = layer(current.id, fallback: current)
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                    GridRow {
                        Text("Name")
                        TextField("", text: l.name)
                    }
                    GridRow {
                        Text("Icon")
                        Picker("", selection: l.icon) {
                            ForEach(DrawingLayer.icons, id: \.self) { Image(systemName: $0).tag($0) }
                        }
                        .labelsHidden().pickerStyle(.menu).fixedSize()
                    }
                    GridRow {
                        Text("Opacity")
                        HStack {
                            Slider(value: l.opacity, in: 0.1...1)
                            Text("\(Int((l.wrappedValue.opacity * 100).rounded()))%").monospacedDigit().frame(width: 38, alignment: .trailing)
                        }
                    }
                }
                .disabled(l.wrappedValue.locked)
                if l.wrappedValue.locked {
                    Label("Locked: new drawings go to another layer.", systemImage: "lock").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    func count(_ l: DrawingLayer) -> Int {
        let ls = layers.wrappedValue
        return list.wrappedValue.filter { DrawingLayers.layer(of: $0, in: ls).id == l.id }.count
    }

    func addLayer() {
        let l = DrawingLayer(name: "Drawings \(layers.wrappedValue.count + 1)")
        layers.wrappedValue.append(l)
        model.drawingTarget[instrument.id] = l.id
    }

    func removeLayer() {
        let ls = layers.wrappedValue, id = current.id
        guard ls.count > 1 else { return }
        list.wrappedValue = DrawingLayers.removeAll(list.wrappedValue, layers: ls, only: id)
        let rest = ls.filter { $0.id != id }
        layers.wrappedValue = rest
        model.drawingTarget[instrument.id] = rest.last?.id
    }

    func move(_ by: Int) {
        var ls = layers.wrappedValue
        guard let i = ls.firstIndex(where: { $0.id == current.id }), ls.indices.contains(i + by) else { return }
        // The first layer also holds drawings with no layer set: pin them to it before reordering.
        let first = ls[0].id
        list.wrappedValue = list.wrappedValue.map { var d = $0; if d.layer == nil || !ls.contains(where: { $0.id == d.layer }) { d.layer = first }; return d }
        ls.swapAt(i, i + by)
        layers.wrappedValue = ls
    }

    // MARK: drawings

    var drawingSection: some View {
        let ls = layers.wrappedValue
        let mine = list.wrappedValue.filter { DrawingLayers.layer(of: $0, in: ls).id == current.id }
        let locked = current.locked
        return VStack(alignment: .leading, spacing: 8) {
            Text("In \(current.name)").font(.headline)
            if mine.isEmpty {
                Text(list.wrappedValue.isEmpty
                     ? "No drawings on \(instrument.symbol). Choose a tool under Draw (the ruler in the toolbar), then click on the price chart."
                     : "No drawings in this layer.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
            } else {
                List(selection: $selection) {
                    ForEach(mine) { d in
                        HStack(spacing: 8) {
                            Toggle("", isOn: drawing(d.id, fallback: d).visible).labelsHidden().toggleStyle(.checkbox).disabled(locked)
                            Image(systemName: d.tool.systemImage).foregroundStyle(Color(hex: d.color)).frame(width: 16)
                            Text(d.note.isEmpty ? d.title : "\(d.note) · \(d.title)").lineLimit(1)
                        }
                        .tag(d.id)
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(minHeight: 80, idealHeight: 140, maxHeight: 200)
                HStack {
                    Button {
                        let id = selection
                        selection = nil
                        list.wrappedValue.removeAll { $0.id == id }
                    } label: { Label("Remove", systemImage: "minus") }
                        .disabled(selection == nil || locked)
                    if ls.count > 1 {
                        Menu {
                            ForEach(ls.filter { $0.id != current.id && !$0.locked }) { l in
                                Button(l.name) { moveSelected(to: l.id) }
                            }
                        } label: { Label("Move to Layer", systemImage: "square.3.layers.3d") }
                            .labelStyle(.titleAndIcon).fixedSize()
                            .disabled(selection == nil || locked)
                    }
                }
                .labelStyle(.iconOnly).controlSize(.small)
                if let d = mine.first(where: { $0.id == selection }) {
                    editor(drawing(d.id, fallback: d)).disabled(locked)
                } else {
                    Text("Select a drawing to change it.").foregroundStyle(.secondary)
                }
            }
        }
    }

    func moveSelected(to layer: UUID) {
        guard let i = list.wrappedValue.firstIndex(where: { $0.id == selection }) else { return }
        list.wrappedValue[i].layer = layer
    }

    func editor(_ d: Binding<Drawing>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Label", text: d.note, prompt: Text("e.g. support"))
            HStack {
                ColorPicker("Colour", selection: Binding(get: { Color(hex: d.wrappedValue.color) }, set: { d.wrappedValue.color = $0.hex }), supportsOpacity: false)
                Spacer()
                Toggle("Dashed", isOn: d.dashed)
            }
            HStack {
                Text("Width")
                Slider(value: d.width, in: 0.5...4, step: 0.25)
            }
            if d.wrappedValue.tool == .horizontal, let a = d.wrappedValue.anchors.first {
                TextField("Price", value: Binding(get: { a.price }, set: { d.wrappedValue.anchors[0].price = $0 }), format: .number)
                Button {
                    model.editingAlert = AlertRule(instrument: instrument, condition: (model.quotes[instrument.id]?.price ?? a.price) < a.price
                                                   ? .priceAbove(a.price) : .priceBelow(a.price))
                } label: { Label("Alert when the price reaches this level…", systemImage: "bell.badge") }
            }
        }
    }
}
