// SPDX-License-Identifier: Apache-2.0
// Compare (several ETFs rebased to 100), Rebalance (new cash towards target weights) and
// Backtest (buying plans and timing rules replayed on history, with costs).
import Charts
import ShareWatchingCore
import SwiftUI

// MARK: - Compare

enum CompareRange: String, CaseIterable, Identifiable {
    case y1 = "1 year", y3 = "3 years", y5 = "5 years", y10 = "10 years", all = "All"
    var id: String { rawValue }
    var years: Double? { switch self { case .y1: 1; case .y3: 3; case .y5: 5; case .y10: 10; case .all: nil } }
}

struct CompareView: View {
    @Environment(AppModel.self) private var model
    @State private var range: CompareRange = .y5
    @State private var bars: [String: [Bar]] = [:]
    @State private var errors: [String: String] = [:]

    var selected: [Instrument] {
        let ids = model.data.compareIDs ?? Array(model.knownInstruments.prefix(3).map(\.id))
        return ids.compactMap { model.instrument($0) }
    }

    var body: some View {
        let sel = selected
        let loaded = sel.filter { bars[$0.id]?.isEmpty == false }
        let from = range.years.map { Date.now.addingTimeInterval(-$0 * 365.25 * 86_400) } ?? .distantPast
        let start = Comparison.commonStart(loaded.map { bars[$0.id]! }, from: from)
        let series: [(Instrument, [ComparePoint])] = start.map { s in loaded.map { ($0, Comparison.normalized(bars[$0.id]!, start: s)) } } ?? []
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Compare").font(.title2.bold())
                    Spacer()
                    Menu {
                        ForEach(model.knownInstruments) { i in
                            Toggle("\(i.symbol)  \(i.name)", isOn: Binding(
                                get: { sel.contains { $0.id == i.id } },
                                set: { on in
                                    var ids = sel.map(\.id)
                                    if on { ids.append(i.id) } else { ids.removeAll { $0 == i.id } }
                                    model.data.compareIDs = ids
                                }))
                        }
                    } label: { Label("ETFs", systemImage: "checklist") }
                        .fixedSize()
                    Picker("", selection: $range) { ForEach(CompareRange.allCases) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 360)
                }
                ForEach(errors.sorted(by: { $0.key < $1.key }), id: \.key) { id, e in
                    Label("\(model.instrument(id)?.symbol ?? id): \(e)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                if let start {
                    Text("Growth of 100 since \(start.formatted(date: .abbreviated, time: .omitted)), the first day all of them have data"
                         + (range.years.map { y in start > from.addingTimeInterval(7 * 86_400) ? " (less than the \(Int(y)) years asked: the provider's history is shorter)" : "" } ?? ""))
                        .font(.callout).foregroundStyle(.secondary)
                    Chart {
                        ForEach(series, id: \.0.id) { inst, pts in
                            ForEach(pts, id: \.date) { p in
                                LineMark(x: .value("Date", p.date), y: .value("Value", p.value))
                                    .foregroundStyle(by: .value("ETF", inst.symbol))
                            }
                        }
                        RuleMark(y: .value("Start", 100)).foregroundStyle(.secondary.opacity(0.4)).lineStyle(StrokeStyle(dash: [3, 3]))
                    }
                    .chartYScale(domain: .automatic(includesZero: false))
                    .frame(height: 360)
                    statsTable(series)
                } else if sel.isEmpty {
                    ContentUnavailableView("Pick ETFs to compare", systemImage: "checklist")
                } else if sel.allSatisfy({ errors[$0.id] != nil }) {
                    ContentUnavailableView("Could not load the history", systemImage: "exclamationmark.triangle",
                                           description: Text(sel.map { "\($0.symbol): \(errors[$0.id] ?? "")" }.joined(separator: "\n")))
                } else {
                    ProgressView("Loading history…").frame(maxWidth: .infinity, minHeight: 200)
                }
                Text("Total return in the listing's own currency, from closing prices; accumulating ETFs include reinvested dividends in their price. Past returns don't predict future ones.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .navigationTitle("Compare")
        .task(id: sel.map(\.id)) { await load(sel) }
    }

    func load(_ sel: [Instrument]) async {
        for i in sel where bars[i.id] == nil {
            do { bars[i.id] = try await model.dailyBars(i); errors[i.id] = nil } catch { errors[i.id] = error.localizedDescription }
        }
    }

    func statsTable(_ series: [(Instrument, [ComparePoint])]) -> some View {
        let ref = series.first?.1
        func pct(_ v: Double?) -> String { v.map(Fmt.percent) ?? "—" }
        return Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
            GridRow {
                Text("ETF").gridColumnAlignment(.leading)
                Text("Total"); Text("Per year"); Text("Volatility"); Text("Largest decline")
                Text("vs \(series.first?.0.symbol ?? "first") per year"); Text("Correlation")
            }
            .font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(series, id: \.0.id) { inst, pts in
                let st = Comparison.stats(pts, reference: inst.id == series.first?.0.id ? nil : ref)
                GridRow {
                    VStack(alignment: .leading) {
                        Text(inst.symbol).bold()
                        Text(inst.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .gridColumnAlignment(.leading)
                    Text(pct(st?.totalReturn)).foregroundStyle(Fmt.color(st?.totalReturn))
                    Text(pct(st?.annualReturn))
                    Text(st?.volatility.map { $0.formatted(.number.precision(.fractionLength(1))) + "%" } ?? "—")
                    Text(pct(st?.maxDrawdown)).foregroundStyle(.red)
                    Text(st?.differenceToReference.map { ($0 >= 0 ? "+" : "") + $0.formatted(.number.precision(.fractionLength(2))) + " pt" } ?? "reference")
                    Text(st?.correlation.map { $0.formatted(.number.precision(.fractionLength(3))) } ?? "—")
                }
                .monospacedDigit()
            }
        }
    }
}

// MARK: - Rebalance

struct RebalanceView: View {
    @Environment(AppModel.self) private var model
    @State private var cash: Double = 1_000

    var body: some View {
        @Bindable var model = model
        let values = model.holdingValues()
        let ids = Array(Set(values.keys).union(model.data.targets.keys)).sorted {
            (values[$0] ?? 0, $1) > (values[$1] ?? 0, $0)
        }
        let lines = Rebalancer.plan(ids.map { RebalanceHolding(id: $0, value: values[$0] ?? 0, target: model.data.targets[$0] ?? 0) },
                                    cash: cash, minOrder: model.data.rebalanceMinOrder)
        let byID = Dictionary(uniqueKeysWithValues: lines.map { ($0.id, $0) })
        let targetSum = ids.map { model.data.targets[$0] ?? 0 }.reduce(0, +)
        let tariff = model.data.activeTariff
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Rebalance").font(.title2.bold())
                Text("Set a target weight per ETF. New money goes to what is furthest below target, so you get back towards the mix without selling (selling costs stock exchange tax, commission and possibly capital gains tax).")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 18) {
                    HStack {
                        Text("New cash \(model.baseSign)")
                        TextField("", value: $cash, format: .number).frame(width: 100)
                    }
                    HStack {
                        Text("Skip orders below \(model.baseSign)")
                        TextField("", value: $model.data.rebalanceMinOrder, format: .number).frame(width: 70)
                    }
                    Picker("Broker", selection: $model.data.activeTariffID) {
                        ForEach(model.data.tariffs) { Text($0.name).tag($0.id) }
                    }
                    .frame(width: 220)
                    Spacer()
                    Menu {
                        ForEach(model.knownInstruments.filter { !ids.contains($0.id) }) { i in
                            Button("\(i.symbol)  \(i.name)") { model.data.targets[i.id] = 0 }
                        }
                    } label: { Label("Add ETF", systemImage: "plus") }
                        .fixedSize()
                }
                if ids.isEmpty {
                    ContentUnavailableView("Nothing to rebalance yet", systemImage: "scalemass",
                                           description: Text("Add your buys under Portfolio, or add an ETF here and give it a target."))
                } else {
                    Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 6) {
                        GridRow {
                            Text("ETF").gridColumnAlignment(.leading)
                            Text("Value"); Text("Now"); Text("Target %"); Text("Drift"); Text("Buy"); Text("≈ Units"); Text("Order cost"); Text("After"); Text("")
                        }
                        .font(.caption.bold()).foregroundStyle(.secondary)
                        ForEach(ids, id: \.self) { id in
                            let inst = model.instrument(id)
                            let l = byID[id]
                            // In the base currency, like the amounts.
                            let price = model.quotes[id].flatMap { q in inst.flatMap { model.toBase(q.price, $0.currency) } }
                            GridRow {
                                Text(inst?.symbol ?? id).bold().gridColumnAlignment(.leading)
                                Text(model.baseSign + " " + Fmt.money(values[id] ?? 0))
                                Text(pct(l?.weight))
                                TextField("", value: Binding(get: { model.data.targets[id] ?? 0 }, set: { model.data.targets[id] = $0 }), format: .number)
                                    .frame(width: 60).multilineTextAlignment(.trailing)
                                Text(l.map { ($0.drift >= 0 ? "+" : "") + $0.drift.formatted(.number.precision(.fractionLength(1))) + " pt" } ?? "—")
                                    .foregroundStyle(abs(l?.drift ?? 0) > 5 ? .orange : .secondary)
                                Text(l.map { $0.buy > 0 ? model.baseSign + " " + Fmt.money($0.buy) : "—" } ?? "—").bold()
                                Text(l.flatMap { b in price.map { b.buy > 0 && $0 > 0 ? (b.buy / $0).formatted(.number.precision(.fractionLength(1))) : "—" } } ?? "—")
                                Text(orderCost(l?.buy ?? 0, inst, tariff))
                                Text(pct(l?.weightAfter))
                                Button { model.data.targets[id] = nil } label: { Image(systemName: "xmark.circle") }
                                    .buttonStyle(.borderless).help("Remove the target")
                                    .disabled(model.data.targets[id] == nil)
                            }
                            .monospacedDigit()
                        }
                    }
                    if abs(targetSum - 100) > 0.01 && targetSum > 0 {
                        Label("Targets add up to \(targetSum.formatted())%: they are scaled to 100%.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if targetSum == 0 {
                        Label("Enter target weights to get buy suggestions.", systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if model.data.allocation.contains(where: { $0.target > 0 }) {
                    Label("Your groups have targets, but none of the groups with a target holds an ETF yet, so this page still uses the targets per ETF. Add ETFs to the groups on Portfolio → Allocation.", systemImage: "info.circle")
                        .font(.caption).foregroundStyle(.orange)
                }
                Text("You can also rebalance over your own groups (US shares, Europe, gold, cash…): give them a target share on Portfolio → Allocation, and this page and the monthly plan follow them.")
                    .font(.caption).foregroundStyle(.secondary)
                Text("Values use live prices. Buying whole units leaves some cash over; order costs use \(tariff.name)'s tariff. Not financial advice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .navigationTitle("Rebalance")
    }

    func pct(_ v: Double?) -> String { v.map { $0.formatted(.number.precision(.fractionLength(1))) + "%" } ?? "—" }

    func orderCost(_ amount: Double, _ inst: Instrument?, _ tariff: BrokerTariff) -> String {
        guard amount > 0, let inst else { return "—" }
        let c = CostCalculator.cost(amount: amount, side: .buy, symbol: inst.symbol, currency: inst.currency,
                                    tariff: tariff, info: model.data.costInfo(for: inst))
        return (c.complete ? model.baseSign + " " : "≥ " + model.baseSign + " ") + Fmt.money(c.total)
    }
}

// MARK: - Backtest

struct BacktestView: View {
    @Environment(AppModel.self) private var model
    @State private var instrument: Instrument?
    @State private var bars: [Bar] = []
    @State private var error: String?
    @State private var monthly: Double = 500
    @State private var startYear: Int?
    @State private var tariffID: String?
    @State private var wholeUnits = true
    @State private var averageDays = 200
    @State private var dipPercent = 10.0

    var strategies: [BuyStrategy] {
        [.lumpSum, .periodic(months: 1), .periodic(months: 3), .belowAverage(days: averageDays), .dip(percent: dipPercent, days: 252)]
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Backtest").font(.title2.bold())
                Text("Replays a monthly saving plan on past prices. Every buy pays commission, stock exchange tax, currency fee and half the spread.")
                    .foregroundStyle(.secondary)
                inputs
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if let inst = instrument, let plan = plan(inst) {
                    let results = strategies.compactMap { Backtester.run($0, plan: plan, bars: bars) }
                    let years = plan.end.timeIntervalSince(plan.start) / (365.25 * 86_400)
                    if years < 3 {
                        Label("Only \(years.formatted(.number.precision(.fractionLength(1)))) years of history: too short to say much about timing rules. Your data provider decides how far back prices go.",
                              systemImage: "exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
                    }
                    resultTable(results)
                    curves(results)
                    frequencyTable(plan)
                } else if instrument != nil {
                    ProgressView("Loading history…").frame(maxWidth: .infinity, minHeight: 160)
                }
                Text("Leftover cash earns nothing here and taxes on the final gain are left out. Rules are tested on the same history they're shown on, so a rule that looks good may just fit the past. Not financial advice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .navigationTitle("Backtest")
        .onAppear { if instrument == nil { instrument = model.knownInstruments.first } }
        .task(id: instrument?.id) {
            guard let i = instrument else { return }
            bars = []
            do { bars = try await model.dailyBars(i); error = nil } catch { self.error = error.localizedDescription }
        }
    }

    var tariff: BrokerTariff { model.data.tariffs.first { $0.id == tariffID } ?? model.data.activeTariff }

    var firstYear: Int? { bars.first.map { Calendar.utcGregorian.component(.year, from: $0.time) } }

    func plan(_ inst: Instrument) -> BacktestPlan? {
        guard let first = bars.first, let last = bars.last else { return nil }
        var start = first.time
        if let y = startYear, let d = Calendar.utcGregorian.date(from: DateComponents(year: y, month: 1, day: 1)), d > start { start = d }
        return BacktestPlan(monthly: monthly, start: start, end: last.time, symbol: inst.symbol, currency: inst.currency,
                            tariff: tariff, info: model.data.costInfo(for: inst), wholeUnits: wholeUnits)
    }

    var inputs: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("ETF")
                Picker("", selection: $instrument) {
                    ForEach(model.knownInstruments) { Text("\($0.symbol)  \($0.name)").tag(Optional($0)) }
                }
                .labelsHidden().frame(maxWidth: 420)
            }
            GridRow {
                Text("Every month")
                HStack {
                    Text("€")
                    TextField("", value: $monthly, format: .number).frame(width: 90)
                    Text("from").padding(.leading, 8)
                    Picker("", selection: $startYear) {
                        Text("the start of the history").tag(Int?.none)
                        if let f = firstYear {
                            ForEach((f...Calendar.utcGregorian.component(.year, from: .now)).reversed(), id: \.self) { Text(String($0)).tag(Optional($0)) }
                        }
                    }
                    .labelsHidden().frame(width: 200)
                }
            }
            GridRow {
                Text("Broker")
                HStack {
                    Picker("", selection: Binding(get: { tariff.id }, set: { tariffID = $0 })) {
                        ForEach(model.data.tariffs) { Text($0.name).tag($0.id) }
                    }
                    .labelsHidden().frame(width: 200)
                    Toggle("Whole units only", isOn: $wholeUnits).padding(.leading, 8)
                }
            }
            GridRow {
                Text("Rules")
                HStack {
                    Text("Average of")
                    Picker("", selection: $averageDays) { ForEach([50, 100, 200], id: \.self) { Text("\($0) days").tag($0) } }
                        .labelsHidden().frame(width: 100)
                    Text("· dip of").padding(.leading, 8)
                    Picker("", selection: $dipPercent) { ForEach([5.0, 10, 15, 20], id: \.self) { Text("\(Int($0))%").tag($0) } }
                        .labelsHidden().frame(width: 80)
                }
            }
        }
    }

    func resultTable(_ results: [BacktestResult]) -> some View {
        let best = results.max { $0.finalValue < $1.finalValue }?.id
        return Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 6) {
            GridRow {
                Text("Strategy").gridColumnAlignment(.leading)
                Text("Paid in"); Text("Value now"); Text("Gain"); Text("Per year"); Text("Costs"); Text("Orders"); Text("Cash left")
            }
            .font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(results) { r in
                GridRow {
                    HStack(spacing: 4) {
                        Text(r.strategy.name).fontWeight(r.id == best ? .bold : .regular)
                        if r.id == best { Image(systemName: "star.fill").foregroundStyle(.yellow).help("Highest value at the end") }
                    }
                    .gridColumnAlignment(.leading)
                    Text("€ " + Fmt.money(r.contributed))
                    Text("€ " + Fmt.money(r.finalValue)).bold()
                    Text("€ " + Fmt.money(r.gain)).foregroundStyle(Fmt.color(r.gain))
                    Text(r.annualReturn.map(Fmt.percent) ?? "—")
                    Text("€ \(Fmt.money(r.costs)) (\(r.costPercent.formatted(.number.precision(.fractionLength(2))))%)")
                    Text("\(r.orders)")
                    Text("€ " + Fmt.money(r.cash))
                }
                .monospacedDigit()
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    func curves(_ results: [BacktestResult]) -> some View {
        Chart {
            ForEach(results) { r in
                ForEach(thin(r.curve), id: \.date) { p in
                    LineMark(x: .value("Date", p.date), y: .value("Value", p.value))
                        .foregroundStyle(by: .value("Strategy", r.strategy.name))
                }
            }
        }
        .chartLegend(position: .bottom)
        .frame(height: 300)
    }

    /// At most ~600 points per line keeps the chart quick.
    func thin(_ p: [ComparePoint]) -> [ComparePoint] {
        let step = max(1, p.count / 600)
        return p.enumerated().filter { $0.offset % step == 0 || $0.offset == p.count - 1 }.map(\.element)
    }

    func frequencyTable(_ plan: BacktestPlan) -> some View {
        let rows = [1, 2, 3, 6, 12].compactMap { m in Backtester.run(.periodic(months: m), plan: plan, bars: bars).map { (m, $0) } }
        return VStack(alignment: .leading, spacing: 6) {
            Text("How often to buy").font(.headline)
            Text("The same €\(Fmt.money(plan.monthly)) a month, bought in one order every 1…12 months at \(plan.tariff.name).")
                .font(.callout).foregroundStyle(.secondary)
            Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 4) {
                GridRow {
                    Text("Buy every").gridColumnAlignment(.leading)
                    Text("Order size"); Text("Orders"); Text("Costs"); Text("% of paid in"); Text("Value now")
                }
                .font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(rows, id: \.0) { m, r in
                    GridRow {
                        Text(m == 1 ? "month" : "\(m) months").gridColumnAlignment(.leading)
                        Text("€ " + Fmt.money(plan.monthly * Double(m)))
                        Text("\(r.orders)")
                        Text("€ " + Fmt.money(r.costs))
                        Text(r.costPercent.formatted(.number.precision(.fractionLength(2))) + "%")
                        Text("€ " + Fmt.money(r.finalValue))
                    }
                    .monospacedDigit()
                }
            }
        }
    }
}
