// SPDX-License-Identifier: Apache-2.0
// The chart inspector's Trading tab: how the instrument trades rather than what it holds. The
// spread now and what it costs on your usual order, the spread through the day (recorded with each
// price refresh), every exchange listing side by side through Saxo, and the premium or discount
// to the fund's NAV when a source for it is set up. The analysis is Core's TradingQualityDesk.
import Charts
import ShareWatchingCore
import SwiftUI

struct TradingPanel: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument

    var desk: TradingQualityDesk { model.quality }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Trading").font(.title3.bold())
                SpreadNow(instrument: instrument)
                Divider()
                SpreadByHour(profile: desk.profile(instrument.id))
                Divider()
                ListingsSection(instrument: instrument)
                Divider()
                NAVSection(instrument: instrument)
                Text("Where else it trades off the exchanges (MTFs, dealers) and money flowing into or out of the fund need institutional data, which no retail source offers.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
        }
    }
}

private struct SpreadNow: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument

    var body: some View {
        let q = model.quotes[instrument.id]
        let ccy = instrument.currency
        VStack(alignment: .leading, spacing: 6) {
            Text("Spread now").font(.headline)
            if let q, let s = q.spreadPercent, let b = q.bid, let a = q.ask {
                LabeledContent("Bid – ask") { Text("\(Fmt.price(b)) – \(Fmt.price(a))").monospacedDigit() }
                LabeledContent("Spread") { Text(TradingQuality.pct(s)).monospacedDigit().foregroundStyle(model.quality.profile(instrument.id)?.isWide(s) == true ? .orange : .primary) }
                if let amount = model.quality.usualOrder(instrument) {
                    LabeledContent("On \(TradingQuality.money(amount, ccy))") {
                        Text(TradingQuality.money(TradingQuality.spreadCost(amount, spread: s), ccy)).monospacedDigit()
                    }
                    .help("Half the spread is paid on each order: what buying or selling this much costs above the middle price. Your usual order size, from your transactions.")
                }
                if q.delayed {
                    Text("Delayed quote, as of \(q.time.formatted(date: .omitted, time: .shortened)).").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Text(q == nil ? "No price yet." : "\(model.config(model.priceSource(instrument).providerID)?.name ?? "The data provider") gives no bid and ask for it. Saxo prices do: Settings › Data Providers › Saxo Bank (prices), “Prices from Saxo”.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(model.quality.warnings(instrument, amount: nil), id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SpreadByHour: View {
    let profile: SpreadProfile?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Through the day").font(.headline)
            if let p = profile, p.enough {
                Text("Usually \(TradingQuality.pct(p.median)): \(p.count) readings over \(p.days) days since \(p.from.formatted(date: .abbreviated, time: .omitted)).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Chart(p.hours) { h in
                    BarMark(x: .value("Hour", h.hour), y: .value("Spread", h.median))
                        .foregroundStyle(h.median > p.median * 1.5 ? Color.orange : Color.accentColor)
                }
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis { AxisMarks(values: [0, 6, 9, 12, 15, 18, 21]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)h") } } }
                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text(TradingQuality.pct(v.as(Double.self) ?? 0)) } } }
                .frame(height: 120)
                if let w = p.widest, let n = p.narrowest, w.hour != n.hour {
                    Text("Widest around \(w.hour)h (\(TradingQuality.pct(w.median))), narrowest around \(n.hour)h (\(TradingQuality.pct(n.median))). Your time.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("The spread is recorded with each price refresh that has a bid and ask\(profile.map { " (\($0.count) so far)" } ?? ""). After a few days this shows when trading it is cheapest.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct ListingsSection: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument

    var body: some View {
        let desk = model.quality
        let check = desk.checks[instrument.id]
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Listings").font(.headline)
                Spacer()
                if desk.checking.contains(instrument.id) {
                    ProgressView().controlSize(.small)
                } else {
                    Button(check == nil ? "Compare" : "Again") { Task { await desk.checkListings(instrument) } }
                        .controlSize(.small)
                        .disabled(!desk.canCheckListings())
                        .help("Every exchange listing of it at Saxo, with its bid, ask and daily volume (a few Saxo requests)")
                }
            }
            if let e = desk.checkErrors[instrument.id] {
                Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let check, !check.listings.isEmpty {
                let best = check.best?.key
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 5) {
                    GridRow {
                        Text("Listing"); Text("Spread").gridColumnAlignment(.trailing); Text("Per day").gridColumnAlignment(.trailing)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                    ForEach(check.listings) { l in
                        GridRow {
                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 4) {
                                    Text(l.instrument.symbol).bold(l.key == best)
                                    if l.current { tag("here", .secondary) }
                                    if l.key == best { tag("cheapest", .green) }
                                }
                                Text("\(l.instrument.exchange) · \(l.instrument.currency)\(l.primary ? " · primary" : "")")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Text(l.spread.map(TradingQuality.pct) ?? "—").monospacedDigit()
                            Text(l.averageTurnover.map { TradingQuality.compact($0) + " " + l.instrument.currency } ?? "—").monospacedDigit()
                                .help(l.averageVolume.map { "\(TradingQuality.compact($0)) units a day on average over the last 20 trading days" } ?? "Saxo gave no volume")
                        }
                    }
                }
                Text("Checked \(check.checked.formatted(date: .omitted, time: .shortened))\(check.isin.map { " by ISIN \($0)" } ?? " by code"). Spreads are Saxo's (often delayed); a listing in another currency adds your bank's exchange cost.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if check == nil, desk.checkErrors[instrument.id] == nil {
                Text(desk.canCheckListings()
                     ? "Compare every exchange listing of it at Saxo: spread, daily volume and currency, and which is cheapest to trade."
                     : "Comparing listings needs Saxo prices: add “Saxo Bank (prices)” under Settings › Data Providers, with a Saxo connection.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    func tag(_ s: String, _ c: Color) -> some View {
        Text(s).font(.caption2).padding(.horizontal, 4).padding(.vertical, 1)
            .background(c.opacity(0.15), in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(c)
    }
}

private struct NAVSection: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument
    @State private var editing = false
    @State private var providerID = ""
    @State private var symbol = ""
    @State private var currency = ""

    var body: some View {
        let desk = model.quality
        let source = model.data.navSources[instrument.id]
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Premium or discount").font(.headline)
                Spacer()
                if !editing {
                    Button(source == nil ? "Set Up…" : "Change…") { start(source) }.controlSize(.small)
                }
            }
            if editing {
                Picker("NAV from", selection: $providerID) {
                    ForEach(model.data.providers.filter { $0.kind != ProviderRegistry.demo }) { Text($0.name).tag($0.id) }
                }
                TextField("Symbol there", text: $symbol)
                TextField("NAV currency", text: $currency, prompt: Text(instrument.currency))
                HStack {
                    if source != nil {
                        Button("Remove", role: .destructive) { desk.setNAVSource(instrument, nil); editing = false }
                    }
                    Spacer()
                    Button("Cancel") { editing = false }
                    Button("Save") {
                        let c = currency.trimmingCharacters(in: .whitespaces).uppercased()
                        desk.setNAVSource(instrument, NAVSource(providerID: providerID, symbol: symbol.trimmingCharacters(in: .whitespaces),
                                                                currency: c.isEmpty ? nil : c))
                        editing = false
                        Task { await read() }
                    }
                    .disabled(providerID.isEmpty || symbol.trimmingCharacters(in: .whitespaces).isEmpty)
                    .keyboardShortcut(.defaultAction)
                }
                .controlSize(.small)
            } else if let r = desk.navReadings[instrument.id] {
                LabeledContent(r.premium >= 0 ? "Premium" : "Discount") {
                    Text(Fmt.percent(r.premium)).monospacedDigit().foregroundStyle(abs(r.premium) >= 0.5 ? .orange : .primary)
                }
                Text("NAV \(Fmt.price(r.nav)) \(instrument.currency) on \(r.navDate.formatted(date: .abbreviated, time: .omitted)), against \(r.sameDay ? "that day's close" : "the latest price") of \(Fmt.price(r.price)).")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else if let e = desk.navErrors[instrument.id] {
                Text(e).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if source == nil, !editing {
                Text("Fund issuers publish the NAV each day. A custom data provider can read it from the issuer's page; the exchange price is then compared with it. The intraday NAV (iNAV) isn't available from these sources.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: "\(instrument.id)|\(source?.providerID ?? "")|\(source?.symbol ?? "")|\(source?.currency ?? "")") { await read() }
    }

    func start(_ s: NAVSource?) {
        providerID = s?.providerID ?? model.data.providers.first { $0.kind == ProviderRegistry.customHTTP }?.id ?? model.data.providers.first { $0.kind != ProviderRegistry.demo }?.id ?? ""
        symbol = s?.symbol ?? ""
        currency = s?.currency ?? ""
        editing = true
    }

    func read() async {
        guard model.data.navSources[instrument.id] != nil else { return }
        let bars = (try? await model.dailyBars(instrument)) ?? []
        await model.quality.readNAV(instrument, bars: bars)
    }
}
