// SPDX-License-Identifier: Apache-2.0
import AppKit
import ShareWatchingCore
import SwiftUI

struct AlertsView: View {
    @Environment(AppModel.self) private var model
    @State private var selected = Set<AlertRule.ID>()

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Alerts").font(.title2.bold())
                Spacer()
                Toggle("Keep checking in the menu bar when the window is closed", isOn: Binding(
                    get: { model.data.keepRunningForAlerts },
                    set: { model.data.keepRunningForAlerts = $0; model.alertsChanged() }))
                    .toggleStyle(.switch).controlSize(.small)
            }
            if !Notifier.shared.available {
                Label("Running outside the app bundle: alerts show here but not as macOS notifications.", systemImage: "bell.slash")
                    .font(.caption).foregroundStyle(.orange)
            }
            if model.data.alerts.isEmpty {
                ContentUnavailableView("No alerts yet", systemImage: "bell",
                                       description: Text("Add one with + or from a chart's bell button."))
                    .frame(maxHeight: 220)
            } else {
                Table(model.data.alerts, selection: $selected) {
                    TableColumn("On") { r in
                        Toggle("", isOn: Binding(get: { r.enabled }, set: { on in
                            if let i = model.data.alerts.firstIndex(where: { $0.id == r.id }) {
                                model.data.alerts[i].enabled = on
                                model.data.alerts[i].armed = true
                                model.alertsChanged()
                            }
                        })).labelsHidden()
                    }
                    .width(30)
                    TableColumn("ETF") { r in Text(r.instrument.symbol).bold() }.width(min: 90, ideal: 110)
                    TableColumn("When") { r in Text(r.condition.text) }.width(min: 180, ideal: 240)
                    TableColumn("Now") { r in
                        if let reading = model.alertReadings[r.id] {
                            Label(reading.detail, systemImage: reading.met ? "circle.fill" : "circle")
                                .foregroundStyle(reading.met ? .orange : .secondary)
                        } else {
                            Text("waiting for data").foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 160, ideal: 240)
                    TableColumn("Last fired") { r in Text(r.lastFired?.formatted(date: .abbreviated, time: .shortened) ?? "—") }
                    TableColumn("Note") { r in Text(r.note) }
                }
                .contextMenu(forSelectionType: AlertRule.ID.self) { ids in
                    if let id = ids.first, let r = model.data.alerts.first(where: { $0.id == id }) {
                        Button("Edit…") { model.editingAlert = r }
                        Button("Delete", role: .destructive) {
                            model.data.alerts.removeAll { ids.contains($0.id) }
                            model.alertsChanged()
                        }
                    }
                } primaryAction: { ids in
                    model.editingAlert = model.data.alerts.first { ids.contains($0.id) }
                }
                .onDeleteCommand {
                    model.data.alerts.removeAll { selected.contains($0.id) }
                    selected = []
                    model.alertsChanged()
                }
                .frame(minHeight: 180)
            }

            HStack {
                Text("Recent alerts").font(.headline)
                Spacer()
                if !model.data.alertEvents.isEmpty { Button("Clear") { model.data.alertEvents.removeAll() } }
            }
            List(model.data.alertEvents) { e in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(e.title).bold()
                        Spacer()
                        Text(e.date.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary)
                    }
                    Text(e.message).font(.callout).foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 120)
            Text("Alerts are checked on each quote refresh (every \(model.data.refreshSeconds) s, or as often as the provider allows) while the app runs. "
                 + "They tell you a condition is met; they are not buy or sell advice.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(16)
        .navigationTitle("Alerts")
        .toolbar {
            ToolbarItem {
                Button { model.editingAlert = newRule() } label: { Label("Add Alert", systemImage: "plus") }
                    .disabled(model.knownInstruments.isEmpty)
            }
        }
    }

    func newRule() -> AlertRule {
        var inst = model.knownInstruments.first!
        if case .instrument(let id) = model.selection, let i = model.instrument(id) { inst = i }
        let p = model.quotes[inst.id]?.price ?? 0
        return AlertRule(instrument: inst, condition: .priceBelow((p * 0.95).cents))
    }
}

struct AlertEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var rule: AlertRule
    @State private var kind: AlertCondition.Kind
    @State private var value: Double
    @State private var ind = IndicatorAlert.suggested(for: IndicatorSpec(kind: .movingAverage, length: 200))

    // Start from the rule's own condition. Set in onAppear instead, the change of kind would
    // reset the value to that kind's default and overwrite the threshold being edited.
    init(rule: AlertRule) {
        _rule = State(initialValue: rule)
        _kind = State(initialValue: rule.condition.kind)
        _value = State(initialValue: rule.condition.value)
    }

    var body: some View {
        Form {
            Picker("ETF", selection: $rule.instrument) {
                // The rule's own symbol too, when it is no longer on a watchlist or in the portfolio.
                ForEach(model.knownInstruments.contains(rule.instrument) ? model.knownInstruments : [rule.instrument] + model.knownInstruments) {
                    Text("\($0.symbol)  \($0.name)").tag($0)
                }
            }
            Picker("Alert when", selection: $kind) {
                ForEach(AlertCondition.Kind.allCases) { Text($0.rawValue).tag($0) }
            }
            if kind == .indicator {
                IndicatorAlertForm(alert: $ind)
            } else {
                TextField(label, value: $value, format: .number)
            }
            if let p = model.quotes[rule.instrument.id]?.price {
                Text("Current price \(Fmt.price(p))").font(.caption).foregroundStyle(.secondary)
            }
            Text(hint).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextField("Note (shown in the notification)", text: $rule.note)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    let c = kind == .indicator ? AlertCondition.indicator(ind) : AlertCondition.make(kind, value)
                    if c != rule.condition { rule.armed = true }
                    rule.condition = c
                    model.saveAlert(rule)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            if case .indicator(let a) = rule.condition { ind = a }
            else if let first = model.data.chart.specs.first { ind = .suggested(for: first) }
        }
        .onChange(of: kind) { old, new in
            guard old != new else { return }
            switch new {
            case .priceAbove, .priceBelow: value = model.quotes[rule.instrument.id]?.price.cents ?? value
            case .dayChangeBelow, .dayChangeAbove: value = 3
            case .dropFromHigh: value = 10
            case .aboveAverage, .belowAverage: value = 200
            case .rsiBelow: value = 30
            case .rsiAbove: value = 70
            case .indicator: break
            }
        }
    }

    var label: String {
        switch kind {
        case .priceAbove, .priceBelow: "Price"
        case .aboveAverage, .belowAverage: "Days"
        case .rsiBelow, .rsiAbove: "RSI level"
        default: "Percent"
        }
    }

    var hint: String {
        switch kind {
        case .dropFromHigh: "Compared with the highest close of the last 252 trading days (about a year)."
        case .aboveAverage, .belowAverage: "Simple moving average of daily closes, with today's live price as the last value. 200 is the common long-term trend line."
        case .rsiBelow, .rsiAbove: "RSI(14) on daily closes: below 30 is usually read as oversold, above 70 as overbought."
        case .indicator: "Any indicator from the chart, on daily bars with the live price as today's. The alert keeps its own copy of the settings. Fires when the condition becomes true."
        default: "Fires once when the condition becomes true, and again only after it has been false."
        }
    }
}

struct IndicatorAlertForm: View {
    @Environment(AppModel.self) private var model
    @Binding var alert: IndicatorAlert

    var choices: [IndicatorSpec] {
        // A market index needs its own prices, which the background checks don't load.
        let chart = model.data.chart.specs.filter { $0.kind != .marketIndex }
        return chart.contains { $0.id == alert.spec.id } ? chart : [alert.spec] + chart
    }

    var body: some View {
        Picker("Indicator", selection: Binding(get: { alert.spec.id }, set: { id in
            if let s = choices.first(where: { $0.id == id }) { alert = .suggested(for: s) }
        })) {
            ForEach(choices) { Text($0.label).tag($0.id) }
        }
        Picker("When", selection: Binding(get: {
            if case .line(let i) = alert.subject { return i }
            return -1
        }, set: { alert.subject = $0 < 0 ? .price : .line($0) })) {
            Text("The price").tag(-1)
            ForEach(Array(alert.spec.lineNames.enumerated()), id: \.offset) { i, n in Text(n).tag(i) }
        }
        Picker("", selection: $alert.above) {
            Text("rises above").tag(true)
            Text("falls below").tag(false)
        }
        .pickerStyle(.segmented)
        Picker("Than", selection: Binding(get: {
            switch alert.target {
            case .value: -2
            case .price: -1
            case .line(let i): i
            }
        }, set: { t in
            switch t {
            case -2: alert.target = .value(alert.spec.levels.first ?? 0)
            case -1: alert.target = .price
            default: alert.target = .line(t)
            }
        })) {
            Text("A level").tag(-2)
            Text("The price").tag(-1)
            ForEach(Array(alert.spec.lineNames.enumerated()), id: \.offset) { i, n in Text(n).tag(i) }
        }
        if case .value(let v) = alert.target {
            TextField("Level", value: Binding(get: { v }, set: { alert.target = .value($0) }), format: .number)
        }
        Text("Alert: \(alert.text)").font(.callout.bold())
    }
}

/// The menu-bar window: recent alerts and a way back to the main window.
struct MenuBarContent: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Share Watching").font(.headline)
            Text("\(model.data.alerts.filter(\.enabled).count) alerts on").font(.caption).foregroundStyle(.secondary)
            if model.planDue {
                Button("Monthly plan: buy day today") {
                    model.selection = .plan
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            Divider()
            if model.data.alertEvents.isEmpty {
                Text("No alerts have fired.").foregroundStyle(.secondary)
            }
            ForEach(model.data.alertEvents.prefix(6)) { e in
                VStack(alignment: .leading, spacing: 1) {
                    Text(e.title).font(.callout.bold())
                    Text("\(e.message) · \(e.date.formatted(date: .omitted, time: .shortened))").font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack {
                Button("Open Share Watching") {
                    openWindow(id: "main")
                    NSApp.activate(ignoringOtherApps: true)
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(12)
        .frame(width: 320)
    }
}

extension Double {
    /// Rounded to two decimals: a price level for an alert (whole units are too coarse for a cheap ETF).
    var cents: Double { (self * 100).rounded() / 100 }
}
