// SPDX-License-Identifier: Apache-2.0
// The Portfolio's Allocation pane: your own groups (US shares, Europe, gold, cash…) with a target
// share each, how far each is from it, and a what-if: prices moving, money in or out, and buying
// (or buying and selling) towards the targets, or towards other targets you try.
import Charts
import ShareWatchingCore
import SwiftUI

struct AllocationView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: AllocationGroup?
    @AppStorage("allocationWhatIf") private var whatIf = false
    @State private var marketMove: Double = -20

    var body: some View {
        let cash = model.cashBalances
        let whatIf = whatIf && !model.data.allocation.isEmpty
        let r = Allocation.compute(groups: model.data.allocation, values: model.holdingValues(), cash: cash.base ?? 0,
                                   scenario: whatIf ? model.allocationScenario : AllocationScenario())
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Target allocation").font(.headline)
                    Spacer()
                    Toggle(isOn: $whatIf) { Label("What If…", systemImage: "wand.and.stars") }
                        .toggleStyle(.button)
                        .disabled(model.data.allocation.isEmpty)
                        .help("Try price moves, money in or out, and other targets without changing anything")
                    Button { editing = AllocationGroup(name: "") } label: { Label("Add Group", systemImage: "plus") }
                }
                if model.data.allocation.isEmpty {
                    ContentUnavailableView {
                        Label("No groups yet", systemImage: "chart.pie")
                    } description: {
                        Text("Make your own groups, such as US shares, Europe, Gold and Cash, put your holdings in them and give each a target share of the total. Money held elsewhere, like a savings account, can count in a group too.")
                    } actions: {
                        Button("Add Group") { editing = AllocationGroup(name: "") }
                    }
                } else {
                    chart(r, whatIf: whatIf)
                    if whatIf { whatIfControls(r) }
                    grid(r, whatIf: whatIf)
                    notes(r, cashMissing: cash.hasAccount && cash.base == nil)
                }
            }
            .padding(.vertical, 4)
        }
        .sheet(item: $editing) { g in
            GroupEditor(group: g, isNew: !model.data.allocation.contains { $0.id == g.id }, values: model.holdingValues()) { saved in
                if let i = model.data.allocation.firstIndex(where: { $0.id == saved.id }) { model.data.allocation[i] = saved }
                else { model.data.allocation.append(saved) }
            } onDelete: { id in
                model.data.allocation.removeAll { $0.id == id }
                model.allocationScenario.moves[id] = nil
                model.allocationScenario.targets[id] = nil
            }
        }
    }

    // MARK: chart

    struct Bar: Identifiable {
        var name: String
        var series: String
        var weight: Double
        var id: String { name + series }
    }

    func chart(_ r: AllocationResult, whatIf: Bool) -> some View {
        // Groups may share a name: number the repeats so each keeps a row of its own.
        var label: [String: String] = [:], count: [String: Int] = [:]
        for l in r.lines {
            let n = l.name.isEmpty ? "Unnamed" : l.name
            count[n, default: 0] += 1
            label[l.id] = count[n]! > 1 ? "\(n) (\(count[n]!))" : n
        }
        var bars = r.lines.map { Bar(name: label[$0.id]!, series: "Now", weight: $0.weight) }
        if whatIf { bars += r.lines.map { Bar(name: label[$0.id]!, series: "What if", weight: $0.weightAfter) } }
        let targets = r.lines.filter { r.targetSum > 0 && $0.id != Allocation.unassignedID && $0.id != Allocation.cashID }
        let top = (r.lines.flatMap { [$0.weight, $0.target] + (whatIf ? [$0.weightAfter, $0.targetAfter] : []) }.max() ?? 0)
        return Chart {
            ForEach(bars) { b in
                BarMark(x: .value("Share", b.weight), y: .value("Group", b.name))
                    .foregroundStyle(by: .value("", b.series))
                    .position(by: .value("", b.series))
            }
            ForEach(targets) { l in
                PointMark(x: .value("Share", whatIf ? l.targetAfter : l.target), y: .value("Group", label[l.id]!))
                    .symbol(.diamond)
                    .symbolSize(70)
                    .foregroundStyle(by: .value("", "Target"))
            }
        }
        .chartXScale(domain: 0...max(10, (top / 5).rounded(.up) * 5 + 2))
        .chartForegroundStyleScale(["Now": Color.accentColor, "What if": Color.orange, "Target": Color.primary])
        .chartXAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Double.self)?.formatted() ?? "")%") } } }
        .frame(height: CGFloat(max(r.lines.count, 2)) * (whatIf ? 34 : 24) + 40)
    }

    // MARK: what-if

    func whatIfControls(_ r: AllocationResult) -> some View {
        @Bindable var model = model
        let s = model.baseSign + " "
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 16) {
                HStack {
                    Text("Money in \(model.baseSign)")
                    TextField("", value: $model.allocationScenario.newMoney, format: .number).frame(width: 100)
                        .help("Negative to take money out")
                }
                Picker("Then", selection: $model.allocationScenario.mode) {
                    ForEach(AllocationScenario.Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .fixedSize()
                Spacer()
                Button("Reset") { model.allocationScenario = AllocationScenario() }
                    .disabled(model.allocationScenario.isEmpty)
            }
            HStack(spacing: 8) {
                Text("Move every group except cash by")
                TextField("", value: $marketMove, format: .number).frame(width: 60).multilineTextAlignment(.trailing)
                Text("%")
                Button("Apply") {
                    for l in r.lines where !l.isCash { model.allocationScenario.moves[l.id] = marketMove == 0 ? nil : marketMove }
                }
                Text("or set a move per group below.").foregroundStyle(.secondary)
                Spacer()
                if !model.allocationScenario.targets.isEmpty {
                    Button("Keep These Targets") {
                        for (id, t) in model.allocationScenario.targets {
                            if let i = model.data.allocation.firstIndex(where: { $0.id == id }) { model.data.allocation[i].target = t }
                        }
                        model.allocationScenario.targets = [:]
                    }
                    .help("Make the targets you tried the groups' own targets")
                }
            }
            HStack(spacing: 20) {
                Text("Total \(s)\(Fmt.money(r.total)) → \(s)\(Fmt.money(r.totalAfter))").bold()
                if r.bought > 0.005 { Text("Bought \(s)\(Fmt.money(r.bought))") }
                if r.sold > 0.005 { Text("Sold \(s)\(Fmt.money(r.sold))").foregroundStyle(.orange) }
                if r.shortfall > 0.005 {
                    Label("\(s)\(Fmt.money(r.shortfall)) more taken out than there is", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }
            .monospacedDigit()
            if model.allocationScenario.mode != .keep && r.scenarioTargetSum == 0 {
                Label("Without targets there is nothing to buy or sell towards: the money stays cash.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if r.sold > 0.005 {
                Text("Selling costs stock exchange tax and commission and may make capital gains tax due. The figures here are before costs and taxes.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Money held elsewhere moves, and is bought or sold, with its group.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(10)
        .background(.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: table

    func grid(_ r: AllocationResult, whatIf: Bool) -> some View {
        let s = model.baseSign + " "
        return Grid(alignment: .trailing, horizontalSpacing: 14, verticalSpacing: 6) {
            GridRow {
                Text("Group").gridColumnAlignment(.leading)
                Text("Value"); Text("Now"); Text("Target %"); Text("Drift"); Text("To target")
                if whatIf { Text("Move %"); Text("Try target %"); Text("Buy / sell"); Text("After"); Text("After %") }
                Text("")
            }
            .font(.caption.bold()).foregroundStyle(.secondary)
            Divider()
            ForEach(r.lines) { l in
                let group = model.data.allocation.first { $0.id == l.id }
                GridRow {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(l.name.isEmpty ? "Unnamed" : l.name).bold()
                        if let group { Text(contents(group)).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        else { Text(l.isCash ? "The cash account: no group counts it" : "Holdings in no group").font(.caption).foregroundStyle(.secondary) }
                    }
                    .gridColumnAlignment(.leading)
                    .frame(maxWidth: 260, alignment: .leading)
                    Text(s + Fmt.money(l.value))
                    Text(pct(l.weight))
                    if let group { targetField(group) } else { Text("—").foregroundStyle(.secondary) }
                    Text(points(l.drift)).foregroundStyle(abs(l.drift) >= 5 ? .orange : .secondary)
                    Text(abs(l.toTarget) < 0.005 ? "—" : (l.toTarget > 0 ? "Buy " : "Sell ") + s + Fmt.money(abs(l.toTarget)))
                        .foregroundStyle(.secondary)
                    if whatIf {
                        moveField(l.id)
                        if let group { tryTargetField(group) } else { Text("—").foregroundStyle(.secondary) }
                        Text(abs(l.change) < 0.005 ? "—" : (l.change > 0 ? "+" : "−") + s + Fmt.money(abs(l.change)))
                            .foregroundStyle(l.change < -0.005 ? .orange : .primary).bold()
                        Text(s + Fmt.money(l.after))
                        Text(pct(l.weightAfter) + "  " + points(l.driftAfter))
                            .foregroundStyle(abs(l.driftAfter) >= 5 && group != nil ? .orange : .primary)
                    }
                    if let group {
                        Button { editing = group } label: { Image(systemName: "pencil") }
                            .buttonStyle(.borderless).help("Edit the group: name, holdings, cash, money held elsewhere")
                    } else { Text("") }
                }
                .monospacedDigit()
            }
        }
    }

    func targetField(_ g: AllocationGroup) -> some View {
        TextField("", value: Binding(get: { g.target }, set: { v in
            if let i = model.data.allocation.firstIndex(where: { $0.id == g.id }) { model.data.allocation[i].target = max(0, v) }
        }), format: .number)
        .frame(width: 56).multilineTextAlignment(.trailing)
    }

    func moveField(_ id: String) -> some View {
        TextField("", value: Binding(get: { model.allocationScenario.moves[id] ?? 0 },
                                     set: { model.allocationScenario.moves[id] = $0 == 0 ? nil : max(-100, $0) }), format: .number)
            .frame(width: 56).multilineTextAlignment(.trailing)
            .help("Price change in percent, e.g. −30 for a fall of 30%")
    }

    func tryTargetField(_ g: AllocationGroup) -> some View {
        TextField("", value: Binding(get: { model.allocationScenario.targets[g.id] ?? g.target },
                                     set: { model.allocationScenario.targets[g.id] = $0 == g.target ? nil : max(0, $0) }), format: .number)
            .frame(width: 56).multilineTextAlignment(.trailing)
            .foregroundStyle(model.allocationScenario.targets[g.id] == nil ? .secondary : .primary)
            .help("A target to try in the what-if; Keep These Targets makes it the group's own")
    }

    func contents(_ g: AllocationGroup) -> String {
        var parts = g.members.compactMap { model.instrument($0)?.symbol }
        if g.includesCash { parts.append("cash account") }
        if g.outside != 0 { parts.append("\(model.baseSign) \(Fmt.money(g.outside)) elsewhere") }
        return parts.isEmpty ? "Empty: edit to add holdings" : parts.joined(separator: ", ")
    }

    @ViewBuilder func notes(_ r: AllocationResult, cashMissing: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if r.targetSum > 0 && abs(r.targetSum - 100) > 0.01 {
                Label("Targets add up to \(r.targetSum.formatted())%: they are scaled to 100%.", systemImage: "info.circle").foregroundStyle(.orange)
            }
            if r.targetSum == 0 {
                Label("Give the groups a target share to see how far each is from it.", systemImage: "info.circle").foregroundStyle(.secondary)
            }
            if !r.overlaps.isEmpty {
                Label("\(r.overlaps.compactMap { model.instrument($0)?.symbol }.joined(separator: ", ")) in more than one group: counted in the first.",
                      systemImage: "exclamationmark.circle").foregroundStyle(.orange)
            }
            if r.lines.contains(where: { ($0.id == Allocation.unassignedID || $0.id == Allocation.cashID) && $0.value != 0 }) {
                Label("Some holdings or the cash are in no group: they count in the total, with a target of 0. Tick “Count the cash account here” on a group for the cash.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
            if cashMissing {
                Label("The cash account holds a currency without an exchange rate: cash is left out.", systemImage: "exclamationmark.circle")
                    .foregroundStyle(.orange)
            }
            Text("Values in \(model.data.baseCurrency) at live prices (holdings without a price at cost). Not financial advice.")
                .foregroundStyle(.secondary)
        }
        .font(.caption)
    }

    func pct(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(1))) + "%" }
    func points(_ v: Double) -> String { (v >= 0 ? "+" : "−") + abs(v).formatted(.number.precision(.fractionLength(1))) + " pt" }
}

/// Name, target, holdings, cash and money held elsewhere of one group.
struct GroupEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var group: AllocationGroup
    /// Fixed when the sheet opens, so the title doesn't change while it closes after Save.
    let isNew: Bool
    var values: [String: Double]
    var onSave: (AllocationGroup) -> Void
    var onDelete: (String) -> Void
    @State private var confirmDelete = false
    // As text: a number field only takes what was typed on Return or leaving it, and Save may come first.
    @State private var targetText = ""
    @State private var outsideText = ""
    @State private var invalid = false

    var body: some View {
        let others = model.data.allocation.filter { $0.id != group.id }
        let cashElsewhere = others.first { $0.includesCash }
        VStack(alignment: .leading, spacing: 12) {
            Text(isNew ? "New Group" : "Edit Group").font(.title3.bold())
            Form {
                TextField("Name", text: $group.name, prompt: Text("e.g. US shares, Europe, Gold, Cash"))
                TextField("Target %", text: $targetText)
                Toggle("Count the cash account here", isOn: $group.includesCash)
                if group.includesCash, let c = cashElsewhere {
                    Text("“\(c.name)” counts the cash account already; it stays there while that group comes first.")
                        .font(.caption).foregroundStyle(.orange)
                }
                TextField("Held elsewhere (\(model.data.baseCurrency))", text: $outsideText)
                if invalid {
                    Text("Enter the target and the amount held elsewhere as numbers.").font(.caption).foregroundStyle(.red)
                }
                Text("Money or assets outside the app that belong here, such as a savings account or gold coins.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("Holdings").font(.headline)
            List {
                ForEach(candidates) { i in
                    let elsewhere = others.first { $0.members.contains(i.id) }
                    Toggle(isOn: Binding(get: { group.members.contains(i.id) }, set: { on in
                        if on { group.members.append(i.id) } else { group.members.removeAll { $0 == i.id } }
                    })) {
                        HStack {
                            Text(i.symbol).bold()
                            Text(i.name).foregroundStyle(.secondary).lineLimit(1)
                            Spacer()
                            if let elsewhere { Text("in \(elsewhere.name)").font(.caption).foregroundStyle(.orange) }
                            if let v = values[i.id] { Text("\(model.baseSign) \(Fmt.money(v))").monospacedDigit().foregroundStyle(.secondary) }
                        }
                    }
                }
            }
            .frame(minHeight: 180)
            HStack {
                if !isNew {
                    Button("Delete Group", role: .destructive) { confirmDelete = true }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    guard let t = Self.number(targetText), let o = Self.number(outsideText) else { invalid = true; return }
                    group.name = group.name.trimmingCharacters(in: .whitespaces)
                    group.target = max(0, t)
                    group.outside = o
                    onSave(group)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(group.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520, height: 560)
        .onAppear {
            targetText = group.target.formatted()
            outsideText = group.outside.formatted()
        }
        .confirmationDialog("Delete “\(group.name)”?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) { onDelete(group.id); dismiss() }
        } message: {
            Text("Its holdings stay in the portfolio; they are no longer in a group.")
        }
    }

    /// A number as typed here (this Mac's decimal separator; grouping allowed); empty is 0.
    static func number(_ text: String) -> Double? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return 0 }
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return f.number(from: t)?.doubleValue ?? Double(t)
    }

    /// Holdings first (largest value first), then the rest of the watchlists.
    var candidates: [Instrument] {
        model.knownInstruments.sorted { (values[$0.id] ?? -1, $1.symbol) > (values[$1.id] ?? -1, $0.symbol) }
    }
}
