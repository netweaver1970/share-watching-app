// SPDX-License-Identifier: Apache-2.0
// Every trigger that fired on a chart's newest bar: when, which symbol and chart, which rule.
// Double-click a row to open that symbol's chart.
import ShareWatchingCore
import SwiftUI

struct TriggerEventsView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: Set<TriggerEvent.ID> = []
    @State private var sort = [KeyPathComparator(\TriggerEvent.date, order: .reverse)]
    @State private var filter = ""

    var rows: [TriggerEvent] {
        let f = filter.trimmingCharacters(in: .whitespaces)
        let all = model.data.triggerEvents.filter {
            f.isEmpty || $0.symbol.localizedCaseInsensitiveContains(f) || $0.rule.localizedCaseInsensitiveContains(f)
        }
        return all.sorted(using: sort)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Trigger events").font(.title2.bold())
                Spacer()
                TextField("Filter by symbol or trigger", text: $filter)
                    .textFieldStyle(.roundedBorder).frame(width: 240)
            }
            Text("Each time a chart's trigger fires on the newest bar. Daily charts of your watchlist symbols are checked in the background with the live price; other intervals while their chart is open. The last 500 are kept.")
                .foregroundStyle(.secondary)
            if model.data.triggerEvents.isEmpty {
                ContentUnavailableView("No trigger events yet", systemImage: "bolt.horizontal",
                                       description: Text("Add triggers to a chart on its Triggers tab."))
                    .frame(maxHeight: .infinity)
            } else {
                Table(rows, selection: $selection, sortOrder: $sort) {
                    TableColumn("Time", value: \.date) { e in
                        Text(e.date.formatted(date: .abbreviated, time: .shortened)).monospacedDigit()
                    }
                    .width(min: 120, ideal: 140)
                    TableColumn("Symbol", value: \.symbol) { e in Text(e.symbol).bold() }
                        .width(min: 60, ideal: 80)
                    TableColumn("Chart", value: \.chart) { e in Text("\(e.chart) · \(e.interval)") }
                        .width(min: 100, ideal: 130)
                    TableColumn("Bar", value: \.barTime) { e in
                        Text(e.interval.hasSuffix("m") || e.interval.hasSuffix("h")
                             ? e.barTime.formatted(date: .abbreviated, time: .shortened)
                             : e.barTime.formatted(date: .abbreviated, time: .omitted)).monospacedDigit()
                    }
                    .width(min: 90, ideal: 120)
                    TableColumn("Trigger", value: \.rule)
                    TableColumn("Price", value: \.price) { e in Text(Fmt.price(e.price)).monospacedDigit() }
                        .width(min: 60, ideal: 80)
                }
                .contextMenu(forSelectionType: TriggerEvent.ID.self) { ids in
                    if let e = event(ids.first) {
                        Button("Open \(e.symbol)'s Chart") { open(e) }
                    }
                    Button("Remove", role: .destructive) { model.removeTriggerEvents(ids); selection.subtract(ids) }
                } primaryAction: { ids in
                    if let e = event(ids.first) { open(e) }
                }
                .onDeleteCommand { model.removeTriggerEvents(selection); selection = [] }
                HStack {
                    Text("\(rows.count) of \(model.data.triggerEvents.count)").foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear All", role: .destructive) { model.removeTriggerEvents(Set(model.data.triggerEvents.map(\.id))); selection = [] }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .navigationTitle("Trigger events")
    }

    func event(_ id: UUID?) -> TriggerEvent? { model.data.triggerEvents.first { $0.id == id } }

    func open(_ e: TriggerEvent) {
        guard model.instrument(e.instrumentID) != nil else { return }
        // On the interval the trigger fired on, so its marker is on the chart.
        if let iv = BarInterval(rawValue: e.interval), model.chart(for: e.instrumentID).interval != iv {
            var c = model.chart(for: e.instrumentID)
            c.interval = iv
            model.setChart(c, for: e.instrumentID)
        }
        model.selection = .instrument(e.instrumentID)
    }
}
