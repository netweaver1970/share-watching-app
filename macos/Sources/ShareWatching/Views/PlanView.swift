// SPDX-License-Identifier: Apache-2.0
// The monthly plan: set it up once, and each month the app lists the orders to place, reminds
// you on the buy day while the market is open, and logs what you did.
import ShareWatchingCore
import SwiftUI

struct PlanView: View {
    @Environment(AppModel.self) private var model
    @State private var lastCloses: [String: Double] = [:]
    @State private var addToPortfolio = true

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Monthly plan").font(.title2.bold())
                if let plan = model.data.plan, plan.enabled {
                    setup
                    mix
                    thisMonth(plan)
                    Divider()
                    RhythmSection(monthly: plan.monthly)
                    history(plan)
                } else {
                    intro
                }
                Text("The app prepares and reminds; you place the orders at your broker. Estimates use \(model.planTariff.name)'s tariff and the last prices. Not financial advice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .navigationTitle("Monthly plan")
        .task(id: model.effectiveTargets.keys.sorted()) { await loadCloses() }
    }

    var intro: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Invest a fixed amount every month, whatever the market does. It takes the timing question off the table, and the history usually favours it over waiting for the right moment (try it on the Backtest page).")
                .fixedSize(horizontal: false, vertical: true)
            Text("You choose the amount, the buy day and your target mix. Each month the app works out which ETFs to buy (whatever is furthest below target first, in whole units, with the costs), reminds you on the buy day while the market is open, and keeps a log.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(model.data.plan == nil ? "Start a monthly plan" : "Restart the monthly plan") { model.startPlan() }
            .buttonStyle(.borderedProminent)
        }
    }

    var setup: some View {
        @Bindable var model = model
        let plan = Binding(get: { model.data.plan! }, set: { model.data.plan = $0; model.alertsChanged() })
        return Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("Every month")
                HStack {
                    Text(model.baseSign)
                    TextField("", value: plan.monthly, format: .number).frame(width: 90)
                    Text("on day").padding(.leading, 6)
                    Picker("", selection: plan.buyDay) { ForEach(1...28, id: \.self) { Text("\($0)").tag($0) } }
                        .labelsHidden().frame(width: 70)
                    Text("(a weekend moves it to Monday)").foregroundStyle(.secondary)
                }
            }
            GridRow {
                Text("Broker")
                HStack {
                    Picker("", selection: Binding(get: { model.planTariff.id }, set: { plan.wrappedValue.tariffID = $0 })) {
                        ForEach(model.data.tariffs) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().frame(width: 200)
                    Toggle("Whole units only", isOn: plan.wholeUnits).padding(.leading, 8)
                }
            }
            GridRow {
                Text("Reminder")
                VStack(alignment: .leading, spacing: 2) {
                    Toggle("Notify me on the buy day while the market is open", isOn: plan.remind)
                    Text("The app keeps running in the menu bar for this when its window is closed.").font(.caption).foregroundStyle(.secondary)
                }
            }
            GridRow {
                Text("")
                Button("Stop the plan", role: .destructive) { model.stopPlan() }
                .controlSize(.small)
            }
        }
    }

    var mix: some View {
        let groups = model.groupTargetsActive
        // The groups' own shares (cash and money held elsewhere included), or the per-ETF targets.
        let targets: [(key: String, value: Double)] = groups
            ? model.data.allocation.filter { $0.target > 0 }.map { (key: $0.name, value: $0.target) }
            : model.data.targets.filter { $0.value > 0 }.sorted { $0.value > $1.value }.map { (key: model.instrument($0.key)?.symbol ?? $0.key, value: $0.value) }
        let sum = targets.map(\.value).reduce(0, +)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(groups ? "Target mix (your groups)" : "Target mix").font(.headline)
                Spacer()
                if groups {
                    Button("Change the Groups…") { UserDefaults.standard.set("allocation", forKey: "portfolioPane"); model.selection = .portfolio }.controlSize(.small)
                } else {
                    Button("Change in Rebalance…") { model.selection = .rebalance }.controlSize(.small)
                }
            }
            if groups {
                Text("Each month's money goes to the groups furthest below target that have ETFs to buy; cash and money held elsewhere count, but aren't bought.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if targets.isEmpty {
                Label("No target mix yet. Set target weights under Rebalance (for example 50% SPYL, 50% XDEW).", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else {
                HStack(spacing: 16) {
                    ForEach(Array(targets.enumerated()), id: \.offset) { _, t in
                        Text("\(t.key) \((t.value / sum * 100).formatted(.number.precision(.fractionLength(0))))%")
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
        }
    }

    func thisMonth(_ plan: InvestmentPlan) -> some View {
        let month = model.planMonth
        let state = PlanEngine.state(plan, log: model.data.planLog, month: month, now: .now)
        let carry = PlanEngine.carry(plan, log: model.data.planLog, before: month)
        let cash = plan.monthly + carry
        let orders = model.planOrders(cash: cash, fallbackPrices: lastCloses)
        let spent = orders.map { $0.amount + $0.cost.total }.reduce(0, +)
        let buyDay = PlanEngine.buyDate(month, day: plan.buyDay)
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(monthName(month)).font(.title3.bold())
                stateBadge(state)
                Spacer()
                if let d = buyDay { Text("Buy day: \(d.formatted(.dateTime.weekday(.wide).day().month()))").foregroundStyle(.secondary) }
            }
            switch state {
            case .done, .skipped:
                let e = model.data.planLog.first { $0.month == month }
                HStack {
                    Text(state == .done ? "Done on \(e?.date.formatted(date: .abbreviated, time: .omitted) ?? "") — \(model.baseSign) \(Fmt.money(e?.invested ?? 0)) invested." : "Skipped this month.")
                    Button("Undo") { model.undoPlanMonth() }.controlSize(.small)
                }
            case .upcoming, .due:
                Text("To invest: \(model.baseSign) \(Fmt.money(cash))" + (carry > 0.005 ? " (\(model.baseSign) \(Fmt.money(plan.monthly)) plus \(model.baseSign) \(Fmt.money(carry)) left over from earlier months)" : ""))
                if orders.isEmpty {
                    HStack {
                        Text(model.effectiveTargets.values.contains { $0 > 0 } ? "Waiting for prices…" : "Set a target mix first.").foregroundStyle(.secondary)
                        Spacer()
                        Button("Skip this month") { model.markPlan(.skipped) }
                    }
                } else {
                    Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow {
                            Text("Buy").gridColumnAlignment(.leading)
                            Text("Units"); Text("Last price"); Text("Limit price"); Text("Amount"); Text("Costs"); Text("Total")
                        }
                        .font(.caption.bold()).foregroundStyle(.secondary)
                        ForEach(orders) { o in
                            GridRow {
                                VStack(alignment: .leading) {
                                    Text(o.instrument.symbol).bold()
                                    Text(o.instrument.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .gridColumnAlignment(.leading)
                                Text(o.units.formatted())
                                Text(Fmt.price(o.nativePrice) + (o.fx != 1 ? " " + Currencies.major(o.instrument.currency).code : "") + (model.quotes[o.id] == nil ? "*" : ""))
                                Text(Fmt.price(o.limit)).help("About 0.2% above the last price: check the ask before you order")
                                Text(model.baseSign + " " + Fmt.money(o.amount))
                                Text((o.cost.complete ? model.baseSign + " " : "≥ " + model.baseSign + " ") + Fmt.money(o.cost.total))
                                Text(model.baseSign + " " + Fmt.money(o.amount + o.cost.total)).bold()
                            }
                            .monospacedDigit()
                        }
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
                    HStack(spacing: 16) {
                        Text("Left over: \(model.baseSign) \(Fmt.money(max(0, cash - spent))) (carried to next month)").foregroundStyle(.secondary)
                        if orders.contains(where: { model.quotes[$0.id] == nil }) {
                            Text("* last close: no live price right now").font(.caption).foregroundStyle(.orange)
                        }
                    }
                    TradingBadge().font(.callout)
                    HStack {
                        Button("I placed these orders") { model.markPlan(.done, orders: orders, addToPortfolio: addToPortfolio) }
                            .buttonStyle(.borderedProminent)
                        Toggle("Add them to Portfolio", isOn: $addToPortfolio)
                            .help("Adds the buys with these estimated prices and costs: correct them from your broker's contract note")
                        Spacer()
                        Button("Skip this month") { model.markPlan(.skipped) }
                    }
                }
            }
        }
        .padding(14)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
    }

    func history(_ plan: InvestmentPlan) -> some View {
        let months = PlanEngine.months(plan, through: .now).dropFirst()
        return VStack(alignment: .leading, spacing: 6) {
            if !months.isEmpty {
                Text("Earlier months").font(.headline)
                let done = model.data.planLog.filter { $0.status == .done && months.contains($0.month) }
                Text("\(done.count) of \(months.count) done · \(model.baseSign) \(Fmt.money(done.map(\.invested).reduce(0, +))) invested through the plan")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(Array(months), id: \.self) { m in
                    let e = model.data.planLog.first { $0.month == m }
                    HStack {
                        Text(monthName(m)).frame(width: 140, alignment: .leading)
                        Text(e?.status.rawValue ?? "Missed").foregroundStyle(e == nil ? .orange : e!.status == .done ? .green : .secondary)
                            .frame(width: 70, alignment: .leading)
                        if let e, e.status == .done { Text(model.baseSign + " " + Fmt.money(e.invested)).monospacedDigit() }
                        if let note = e?.note, !note.isEmpty { Text(note).foregroundStyle(.secondary) }
                        Spacer()
                        // Earlier months can be put right: marked done or skipped afterwards, or cleared.
                        if e == nil {
                            Button("Done") { model.markPlan(.done, month: m) }
                                .help("You bought this month: counts as the monthly amount spent")
                            Button("Skip") { model.markPlan(.skipped, month: m) }
                        } else {
                            Button("Undo") { model.undoPlanMonth(m) }
                                .help(e?.status == .done ? "Clear this month and remove the buys it added to Portfolio" : "Clear this month")
                        }
                    }
                    .controlSize(.small)
                    .font(.callout)
                }
            }
        }
    }

    func stateBadge(_ s: PlanState) -> some View {
        let (text, color): (String, Color) = switch s {
        case .due: ("Due", .orange)
        case .upcoming: ("Coming up", .secondary)
        case .done: ("Done", .green)
        case .skipped: ("Skipped", .secondary)
        }
        return Text(text).font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule()).foregroundStyle(color)
    }

    func monthName(_ key: String) -> String {
        let p = key.split(separator: "-").compactMap { Int($0) }
        guard p.count == 2, let d = PlanEngine.brussels.date(from: DateComponents(year: p[0], month: p[1], day: 15)) else { return key }
        return d.formatted(.dateTime.month(.wide).year())
    }

    func loadCloses() async {
        for id in model.effectiveTargets.keys {
            guard let inst = model.instrument(id),
                  let b = try? await RequestPriority.$current.withValue(.backfill, operation: { try await model.dailyBars(inst) }),
                  let c = b.last?.close else { continue }
            lastCloses[id] = c
        }
    }
}
