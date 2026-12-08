// SPDX-License-Identifier: Apache-2.0
// One instrument: its daily chart (line or candles, with the 200-day average), today's price in
// context (52-week range, distance from the 200-day average, drawdowns), your position and journal.
import Charts
import ShareWatchingCore
import SwiftUI

struct ChartView: View {
    @Environment(PhoneModel.self) private var model
    var instrumentID: String

    enum Span: String, CaseIterable, Identifiable {
        case m1 = "1M", m3 = "3M", m6 = "6M", y1 = "1Y", y5 = "5Y", max = "Max"
        var id: String { rawValue }
        var days: Double? {
            switch self {
            case .m1: 31
            case .m3: 92
            case .m6: 183
            case .y1: 366
            case .y5: 5 * 366
            case .max: nil
            }
        }
    }

    enum Style: String, CaseIterable, Identifiable {
        case line = "Line", candles = "Candles"
        var id: String { rawValue }
    }

    @State private var bars: [Bar] = []
    @State private var error: String?
    @State private var loading = true
    @State private var span: Span = .y1
    @State private var style: Style = .line
    @State private var writing = false
    @State private var recording: Trade?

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
                    Picker("Span", selection: $span) {
                        ForEach(Span.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    chart
                        .frame(height: 260)
                    Picker("Style", selection: $style) {
                        ForEach(Style.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
            }
            if let ctx { ContextSection(ctx: ctx, currency: inst.currency) }
            if let p = model.position(inst.id) { PositionSection(p: p, price: q?.price ?? bars.last?.close) }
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
    }

    var shown: [Bar] {
        guard let d = span.days, let last = bars.last else { return bars }
        let from = last.time.addingTimeInterval(-d * 86_400)
        return bars.filter { $0.time >= from }
    }

    /// The 200-day average over the shown span (computed over the whole history).
    var sma200: [(Date, Double)] {
        guard bars.count >= 200 else { return [] }
        let from = shown.first?.time ?? .distantPast
        var out: [(Date, Double)] = []
        var sum = bars.prefix(199).map(\.close).reduce(0, +)
        for i in 199..<bars.count {
            sum += bars[i].close
            if bars[i].time >= from { out.append((bars[i].time, sum / 200)) }
            sum -= bars[i - 199].close
        }
        return out
    }

    @ViewBuilder var chart: some View {
        if loading && bars.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let error, bars.isEmpty {
            ContentUnavailableView("No price history", systemImage: "chart.xyaxis.line", description: Text(error))
        } else {
            let b = shown
            let avg = sma200
            // The 200-day line counts too, so it never runs outside the plot.
            let lo = (b.map(\.low) + avg.map(\.1)).min() ?? 0, hi = (b.map(\.high) + avg.map(\.1)).max() ?? 1
            let pad = max((hi - lo) * 0.05, hi * 0.001)
            let up = (b.last?.close ?? 0) >= (b.first?.close ?? 0)
            Chart {
                if style == .line {
                    ForEach(b, id: \.time) { bar in
                        LineMark(x: .value("Date", bar.time), y: .value("Close", bar.close))
                            .foregroundStyle(up ? Color.green : Color.red)
                            .interpolationMethod(.linear)
                    }
                } else {
                    ForEach(b, id: \.time) { bar in
                        let rising = bar.close >= bar.open
                        RuleMark(x: .value("Date", bar.time, unit: .day), yStart: .value("Low", bar.low), yEnd: .value("High", bar.high))
                            .foregroundStyle(rising ? Color.green : Color.red)
                            .lineStyle(StrokeStyle(lineWidth: 1))
                        RectangleMark(x: .value("Date", bar.time, unit: .day),
                                      yStart: .value("Open", min(bar.open, bar.close)),
                                      yEnd: .value("Close", max(bar.open, bar.close, min(bar.open, bar.close) + pad * 0.02)),
                                      width: .ratio(0.7))
                            .foregroundStyle(rising ? Color.green : Color.red)
                    }
                }
                ForEach(avg, id: \.0) { p in
                    LineMark(x: .value("Date", p.0), y: .value("200-day", p.1), series: .value("Series", "SMA200"))
                        .foregroundStyle(.blue.opacity(0.7))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                }
            }
            .chartYScale(domain: (lo - pad)...(hi + pad))
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
        }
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
        // Candles stay readable for a year of days; a longer span starts as a line.
        if span.days == nil || (span.days ?? 0) > 400 { style = .line }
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
