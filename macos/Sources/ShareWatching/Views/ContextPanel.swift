// SPDX-License-Identifier: Apache-2.0
// The chart's inspector: today's price against its 52-week range and 200-day average, and how
// deep past drawdowns went and how long they took to recover. Plus the trading-window badge.
import ShareWatchingCore
import SwiftUI

struct ContextPanel: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument
    /// A past decline was clicked: the chart shows it.
    var onDecline: ((Drawdown) -> Void)?
    @State private var picked: Date?
    @State private var bars: [Bar] = []
    @State private var error: String?
    @State private var threshold = 10.0

    var context: MarketContext? {
        ContextAnalysis.context(bars, livePrice: model.quotes[instrument.id]?.price, threshold: threshold)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Context").font(.title3.bold())
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                } else if let c = context {
                    now(c)
                    Divider()
                    history(c)
                    Divider()
                    OddsSection(instrument: instrument, bars: bars)
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(14)
        }
        .task(id: instrument.id) {
            do { bars = try await model.dailyBars(instrument); error = nil } catch { self.error = error.localizedDescription }
        }
    }

    func now(_ c: MarketContext) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            row("Price", Fmt.price(c.price), nil)
            row("From 52-week high", Fmt.percent(c.fromHigh52), c.fromHigh52, help: "High \(Fmt.price(c.high52))")
            row("Above 52-week low", Fmt.percent(c.fromLow52), c.fromLow52, help: "Low \(Fmt.price(c.low52))")
            if let d = c.fromSMA200 {
                row("From 200-day average", Fmt.percent(d), d, help: "Average \(Fmt.price(c.sma200!))")
            } else {
                row("From 200-day average", "needs 200 days", nil)
            }
            row("Below highest close", c.currentDrawdown < -0.005 ? Fmt.percent(c.currentDrawdown) : "at the high", c.currentDrawdown,
                help: "Highest close \(Fmt.price(c.allTimeHigh)) on \(c.allTimeHighDate.formatted(date: .abbreviated, time: .omitted))")
            if c.currentDrawdown < -1 {
                let finished = c.drawdowns.filter { $0.recoveryDate != nil }.count
                Text("Of the \(finished) recovered declines of \(Int(threshold))% or more in this history, \(c.pastAtLeastThisDeep) went at least this deep.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func history(_ c: MarketContext) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Past declines").font(.headline)
                Spacer()
                Picker("", selection: $threshold) {
                    Text("≥ 5%").tag(5.0); Text("≥ 10%").tag(10.0); Text("≥ 20%").tag(20.0)
                }
                .labelsHidden().frame(width: 80)
            }
            Text("Click one to see it on the chart.").font(.caption).foregroundStyle(.secondary)
            Text("History from \(c.historyStart.formatted(date: .abbreviated, time: .omitted)) — your data provider decides how far back.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if c.drawdowns.isEmpty {
                Text("None in this history.").foregroundStyle(.secondary)
            }
            ForEach(c.drawdowns.prefix(12)) { d in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(Fmt.percent(d.depth)).bold().foregroundStyle(.red)
                        Spacer()
                        Text(d.peakDate.formatted(.dateTime.month(.abbreviated).year())).foregroundStyle(.secondary)
                    }
                    Text(d.daysToRecover.map { "\(d.daysDown) days down, \($0) days to recover" } ?? "\(d.daysDown) days down, not recovered yet")
                        .font(.caption).foregroundStyle(.secondary)
                }
                .monospacedDigit()
                .padding(.vertical, 3).padding(.horizontal, 5)
                .background(picked == d.id ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
                .onTapGesture { picked = d.id; onDecline?(d) }
                .help("Show this decline and its recovery on the chart, in the finest interval that holds it (Back returns)")
            }
        }
    }

    func row(_ label: String, _ value: String, _ v: Double?, help: String = "") -> some View {
        HStack {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(v.map { Fmt.color($0) } ?? .primary)
        }
        .help(help)
    }
}

/// Status-bar line: whether Europe and New York are both open (usually the tightest spreads).
struct TradingBadge: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { ctx in
            let st = TradingWindow.status(at: ctx.date)
            let t = { (d: Date) in d.formatted(date: .omitted, time: .shortened) }
            HStack(spacing: 5) {
                Circle().fill(color(st.phase)).frame(width: 7, height: 7)
                switch st.phase {
                case .overlap: Text("Europe + US open until \(t(st.until!)) · best time to trade")
                case .europe: Text("Europe open" + (st.nextOverlap.map { d in Calendar.current.isDate(d, inSameDayAs: ctx.date) ? " · US opens \(t(d))" : "" } ?? ""))
                case .us: Text("Only US open · European market closed")
                case .closed: Text("Markets closed" + (st.nextOverlap.map { " · next overlap \($0.formatted(.dateTime.weekday(.abbreviated))) \(t($0))" } ?? ""))
                }
            }
            .help("European S&P 500 ETFs usually have the tightest spreads while New York is also open. Holidays are not taken into account.")
        }
    }

    func color(_ p: TradingPhase) -> Color {
        switch p {
        case .overlap: .green
        case .europe: .yellow
        case .us, .closed: .secondary
        }
    }
}
