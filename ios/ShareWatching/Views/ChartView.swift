// SPDX-License-Identifier: Apache-2.0
// One instrument: its chart (the Mac's setup: style, indicators, triggers, drawings), today's price
// in context (52-week range, distance from the 200-day average, drawdowns), your position and journal.
import Charts
import ShareWatchingCore
import SwiftUI

struct ChartView: View {
    @Environment(PhoneModel.self) private var model
    var instrumentID: String

    @State private var bars: [Bar] = []
    @State private var error: String?
    @State private var loading = true
    @State private var writing = false
    @State private var recording: Trade?
    @State private var trading: TicketStart?

    var body: some View {
        if let inst = model.instrument(instrumentID) {
            content(inst)
        } else {
            ContentUnavailableView("Not on this device", systemImage: "questionmark.circle",
                                   description: Text("This instrument is no longer in a watchlist or the portfolio."))
        }
    }

    func content(_ inst: Instrument) -> some View {
        let q = model.quotes[inst.id]
        let ctx = ContextAnalysis.context(bars, livePrice: q?.price)
        return List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text(inst.name.isEmpty ? inst.symbol : inst.name).font(.subheadline).foregroundStyle(.secondary)
                    HStack(alignment: .firstTextBaseline) {
                        Text("\(Fmt.price(q?.price ?? bars.last?.close)) \(inst.currency)").font(.title.bold()).monospacedDigit()
                        if let c = q?.changePercent {
                            Text(Fmt.percent(c)).foregroundStyle(Fmt.color(c)).monospacedDigit()
                        }
                    }
                    if q == nil, let p = model.priceProblem(inst) {
                        Text(p).font(.caption).foregroundStyle(.orange)
                    }
                }
                PriceChart(instrument: inst)
                    .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
            }
            if let ctx { ContextSection(ctx: ctx, currency: inst.currency) }
            if let p = model.position(inst.id) { PositionSection(p: p, price: q?.price ?? bars.last?.close) }
            TradingSummarySection(instrument: inst)
            if !model.data.brokers.isEmpty {
                let orders = model.data.brokerOrders.filter { $0.request.instrument.id == inst.id && !$0.hidden }
                Section("Trade") {
                    HStack {
                        Button { trading = TicketStart(instrument: inst, side: .buy) } label: { Text("Buy…").frame(maxWidth: .infinity) }
                        Button { trading = TicketStart(instrument: inst, side: .sell) } label: { Text("Sell…").frame(maxWidth: .infinity) }
                    }
                    .buttonStyle(.bordered)
                    ForEach(orders.prefix(5)) { o in
                        NavigationLink { OrderDetailView(id: o.id) } label: { OrderRow(order: o) }
                    }
                }
            }
            Section {
                Button { recording = model.data.newTransaction(inst, price: q?.price) } label: {
                    Label("Record a Transaction…", systemImage: "plus.circle")
                }
            } footer: {
                Text("A buy, sell or dividend at your bank, for the portfolio.")
            }
            Section("Journal") {
                let entries = model.data.journal.filter { $0.instrumentID == inst.id }
                ForEach(entries) { e in NavigationLink { JournalDetail(id: e.id) } label: { JournalRow(e: e) } }
                Button { writing = true } label: { Label("New Entry", systemImage: "square.and.pencil") }
            }
        }
        .navigationTitle(inst.symbol)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: instrumentID) { await load(inst) }
        .refreshable {
            await model.refreshQuotes()
            await load(inst)
        }
        .sheet(isPresented: $writing) { NewJournalEntry(preset: inst) }
        .sheet(item: $recording) { TransactionEditorSheet(transaction: $0) }
        .sheet(item: $trading) { OrderTicketSheet(start: $0) }
    }

    func load(_ inst: Instrument) async {
        loading = true
        defer { loading = false }
        do {
            bars = try await model.bars(for: inst).filter(\.isValid)
            error = nil
        } catch {
            self.error = PhoneModel.explain(error, model.config(model.priceSource(inst).providerID))
        }
    }
}

/// Today's price in perspective (MarketContext from Core).
struct ContextSection: View {
    var ctx: MarketContext
    var currency: String
    var body: some View {
        Section {
            LabeledContent("52-week high") { row(ctx.high52, ctx.fromHigh52) }
            LabeledContent("52-week low") { row(ctx.low52, ctx.fromLow52) }
            if let s = ctx.sma200 { LabeledContent("200-day average") { row(s, ctx.fromSMA200) } }
            LabeledContent("From the highest close") {
                Text(Fmt.percent(ctx.currentDrawdown)).foregroundStyle(Fmt.color(ctx.currentDrawdown)).monospacedDigit()
            }
            if ctx.currentDrawdown < -0.5 {
                Text("Highest close \(Fmt.price(ctx.allTimeHigh)) on \(ctx.allTimeHighDate.formatted(date: .abbreviated, time: .omitted)). "
                     + "Since \(ctx.historyStart.formatted(.dateTime.year())), \(ctx.pastAtLeastThisDeep) earlier fall\(ctx.pastAtLeastThisDeep == 1 ? "" : "s") went at least this deep and recovered.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("In context")
        }
        if !ctx.drawdowns.isEmpty {
            Section("Largest falls") {
                ForEach(ctx.drawdowns.prefix(4)) { d in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(d.peakDate.formatted(.dateTime.month(.abbreviated).year()))
                            Text(d.recoveryDate == nil ? "not recovered yet" : "recovered in \(d.daysToRecover ?? 0) days")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(Fmt.percent(d.depth)).foregroundStyle(.red).monospacedDigit()
                    }
                }
            }
        }
    }

    func row(_ value: Double, _ pct: Double?) -> some View {
        HStack {
            Text(Fmt.price(value)).monospacedDigit()
            Text(Fmt.percent(pct)).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

struct PositionSection: View {
    var p: Position
    var price: Double?
    var body: some View {
        let cur = p.instrument.currency
        Section("Your position") {
            LabeledContent("Quantity", value: Fmt.quantity(p.quantity))
            LabeledContent("Average cost", value: Fmt.money(p.averageCost, cur))
            LabeledContent("Value", value: Fmt.money(p.marketValue(price), cur))
            LabeledContent("Gain") {
                Text("\(Fmt.money(p.unrealised(price), cur))  \(Fmt.percent(p.unrealisedPercent(price)))")
                    .foregroundStyle(Fmt.color(p.unrealised(price))).monospacedDigit()
            }
        }
    }
}
