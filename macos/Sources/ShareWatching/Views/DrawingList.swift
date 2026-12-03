// SPDX-License-Identifier: Apache-2.0
// The symbol's drawings in the chart's side panel: show or hide, recolour, name, remove.
import ShareWatchingCore
import SwiftUI

struct DrawingList: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument
    @State private var selection: UUID?

    var body: some View {
        let list = Binding(get: { model.data.drawings[instrument.id] ?? [] },
                           set: { model.data.drawings[instrument.id] = $0.isEmpty ? nil : $0 })
        VStack(alignment: .leading, spacing: 10) {
            Text("Drawings").font(.title3.bold())
            if list.wrappedValue.isEmpty {
                Text("No drawings on \(instrument.symbol). Choose a tool under Draw (the ruler in the toolbar), then click on the price chart.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                Spacer()
            } else {
                List(selection: $selection) {
                    ForEach(list) { $d in
                        HStack(spacing: 8) {
                            Toggle("", isOn: $d.visible).labelsHidden().toggleStyle(.checkbox)
                            Image(systemName: d.tool.systemImage).foregroundStyle(Color(hex: d.color)).frame(width: 16)
                            Text(d.note.isEmpty ? d.title : "\(d.note) · \(d.title)").lineLimit(1)
                        }
                        .tag(d.id)
                    }
                    .onDelete { list.wrappedValue.remove(atOffsets: $0) }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(minHeight: 100, idealHeight: 160, maxHeight: 220)
                HStack {
                    Button { list.wrappedValue.removeAll { $0.id == selection } } label: { Label("Remove", systemImage: "minus") }
                        .disabled(selection == nil)
                }
                .labelStyle(.iconOnly).controlSize(.small)
                Divider()
                if let i = list.wrappedValue.firstIndex(where: { $0.id == selection }) {
                    let d = Binding(get: { list.wrappedValue[i] }, set: { list.wrappedValue[i] = $0 })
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
                } else {
                    Text("Select a drawing to change it.").foregroundStyle(.secondary)
                }
                Spacer()
            }
        }
        .padding(14)
    }
}
