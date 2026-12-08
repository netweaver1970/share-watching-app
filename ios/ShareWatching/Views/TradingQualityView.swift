// SPDX-License-Identifier: Apache-2.0
// How an instrument trades rather than what it holds, on the iPhone and iPad: the spread now and
// what it costs on your usual order, the spread through the day (recorded with each price
// refresh on this device), every exchange listing side by side through Saxo, and the premium or
// discount to the fund's NAV when a source for it is set up. The analysis is Core's
// TradingQualityDesk, the same as the Mac's Trading tab.
import Charts
import ShareWatchingCore
import SwiftUI

/// On the instrument's page: the spread now, any warning, and the way to the details.
struct TradingSummarySection: View {
    @Environment(PhoneModel.self) private var model
    let instrument: Instrument

    var body: some View {
        let q = model.quotes[instrument.id]
        Section("Trading") {
            if let s = q?.spreadPercent {
                LabeledContent("Spread") {
                    Text(TradingQuality.pct(s)).monospacedDigit()
                        .foregroundStyle(model.quality.profile(instrument.id)?.isWide(s) == true ? .orange : .primary)
                }
            }
            ForEach(model.quality.warnings(instrument, amount: nil), id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
            NavigationLink { TradingQualityView(instrument: instrument) } label: {
                Text("Spread, Listings and NAV")
            }
        }
    }
}

struct TradingQualityView: View {
    @Environment(PhoneModel.self) private var model
    let instrument: Instrument

    var body: some View {
        List {
            spreadNow
            byHour
            ListingsSection(instrument: instrument)
            NAVSection(instrument: instrument)
            Section {} footer: {
                Text("Where else it trades off the exchanges (MTFs, dealers) and money flowing into or out of the fund need institutional data, which no retail source offers.")
            }
        }
        .navigationTitle("Trading")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.refreshQuotes() }
    }

    @ViewBuilder var spreadNow: some View {
        let q = model.quotes[instrument.id]
        let ccy = instrument.currency
        Section {
            if let q, let s = q.spreadPercent, let b = q.bid, let a = q.ask {
                LabeledContent("Bid – ask") { Text("\(Fmt.price(b)) – \(Fmt.price(a))").monospacedDigit() }
                LabeledContent("Spread") {
                    Text(TradingQuality.pct(s)).monospacedDigit()
                        .foregroundStyle(model.quality.profile(instrument.id)?.isWide(s) == true ? .orange : .primary)
                }
                if let amount = model.quality.usualOrder(instrument) {
                    LabeledContent("On \(TradingQuality.money(amount, ccy))") {
                        Text(TradingQuality.money(TradingQuality.spreadCost(amount, spread: s), ccy)).monospacedDigit()
                    }
                }
            } else {
                Text(q == nil ? "No price yet." : "\(model.config(model.priceSource(instrument).providerID)?.name ?? "The data provider") gives no bid and ask for it. Saxo prices do (set up on the Mac: Settings › Data Providers › Saxo Bank (prices), “Prices from Saxo”).")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.quality.warnings(instrument, amount: nil), id: \.self) { w in
                Label(w, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.orange)
            }
        } header: {
            Text("Spread now")
        } footer: {
            if let q, q.spreadPercent != nil {
                Text("Half the spread is paid on each order. The amount is your usual order size, from your transactions."
                     + (q.delayed ? " Delayed quote, as of \(q.time.formatted(date: .omitted, time: .shortened))." : ""))
            }
        }
    }

    @ViewBuilder var byHour: some View {
        let profile = model.quality.profile(instrument.id)
        Section {
            if let p = profile, p.enough {
                Chart(p.hours) { h in
                    BarMark(x: .value("Hour", h.hour), y: .value("Spread", h.median))
                        .foregroundStyle(h.median > p.median * 1.5 ? Color.orange : Color.accentColor)
                }
                .chartXScale(domain: -0.5...23.5)
                .chartXAxis { AxisMarks(values: [0, 6, 9, 12, 15, 18, 21]) { v in AxisGridLine(); AxisValueLabel { Text("\(v.as(Int.self) ?? 0)h") } } }
                .chartYAxis { AxisMarks { v in AxisGridLine(); AxisValueLabel { Text(TradingQuality.pct(v.as(Double.self) ?? 0)) } } }
                .frame(height: 140)
                LabeledContent("Usually", value: TradingQuality.pct(p.median))
                if let w = p.widest, let n = p.narrowest, w.hour != n.hour {
                    LabeledContent("Widest", value: "around \(w.hour)h · \(TradingQuality.pct(w.median))")
                    LabeledContent("Narrowest", value: "around \(n.hour)h · \(TradingQuality.pct(n.median))")
                }
            } else {
                Text("The spread is recorded with each price refresh that has a bid and ask\(profile.map { " (\($0.count) so far)" } ?? ""). After a few days this shows when trading it is cheapest.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } header: {
            Text("Through the day")
        } footer: {
            if let p = profile, p.enough {
                Text("\(p.count) readings on this device over \(p.days) days since \(p.from.formatted(date: .abbreviated, time: .omitted)). Hours in your time.")
            }
        }
    }
}

private struct ListingsSection: View {
    @Environment(PhoneModel.self) private var model
    let instrument: Instrument

    var body: some View {
        let desk = model.quality
        let check = desk.checks[instrument.id]
        Section {
            if let check, !check.listings.isEmpty {
                let best = check.best?.key
                ForEach(check.listings) { l in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(l.instrument.symbol).bold(l.key == best)
                                if l.current { tag("here", .secondary) }
                                if l.key == best { tag("cheapest", .green) }
                            }
                            Text("\(l.instrument.exchange) · \(l.instrument.currency)\(l.primary ? " · primary" : "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(l.spread.map(TradingQuality.pct) ?? "—").monospacedDigit()
                            Text(l.averageTurnover.map { TradingQuality.compact($0) + " " + l.instrument.currency + " a day" } ?? "no volume")
                                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        }
                    }
                }
            }
            if let e = desk.checkErrors[instrument.id] {
                Text(e).font(.callout).foregroundStyle(.orange)
            }
            if desk.checking.contains(instrument.id) {
                HStack { Text("Asking Saxo…"); Spacer(); ProgressView() }
            } else {
                Button(check == nil ? "Compare Listings" : "Compare Again") { Task { await desk.checkListings(instrument) } }
                    .disabled(!desk.canCheckListings())
            }
        } header: {
            Text("Listings")
        } footer: {
            if let check {
                Text("Checked \(check.checked.formatted(date: .omitted, time: .shortened))\(check.isin.map { " by ISIN \($0)" } ?? " by code"). Spreads are Saxo's (often delayed); a listing in another currency adds your bank's exchange cost.")
            } else {
                Text(desk.canCheckListings()
                     ? "Every exchange listing of it at Saxo: spread, daily volume and currency, and which is cheapest to trade."
                     : "Comparing listings needs Saxo prices: add “Saxo Bank (prices)” on the Mac (Settings › Data Providers) and sign in to Saxo here under Sync & Keys.")
            }
        }
    }

    func tag(_ s: String, _ c: Color) -> some View {
        Text(s).font(.caption2).padding(.horizontal, 4).padding(.vertical, 1)
            .background(c.opacity(0.15), in: RoundedRectangle(cornerRadius: 3)).foregroundStyle(c)
    }
}

private struct NAVSection: View {
    @Environment(PhoneModel.self) private var model
    let instrument: Instrument
    @State private var editing = false

    var body: some View {
        let desk = model.quality
        let source = model.data.navSources[instrument.id]
        Section {
            if let r = desk.navReadings[instrument.id] {
                LabeledContent(r.premium >= 0 ? "Premium" : "Discount") {
                    Text(Fmt.percent(r.premium)).monospacedDigit().foregroundStyle(abs(r.premium) >= 0.5 ? .orange : .primary)
                }
                LabeledContent("NAV", value: "\(Fmt.price(r.nav)) \(instrument.currency) · \(r.navDate.formatted(date: .abbreviated, time: .omitted))")
                LabeledContent(r.sameDay ? "Close that day" : "Latest price", value: Fmt.price(r.price))
            } else if let e = desk.navErrors[instrument.id] {
                Text(e).font(.callout).foregroundStyle(.orange)
            }
            Button(source == nil ? "Set Up a NAV Source…" : "Change the NAV Source…") { editing = true }
        } header: {
            Text("Premium or discount")
        } footer: {
            Text("Fund issuers publish the NAV each day. A custom data provider can read it from the issuer's page; the exchange price is then compared with it. The intraday NAV (iNAV) isn't available from these sources.")
        }
        .task(id: "\(instrument.id)|\(source?.providerID ?? "")|\(source?.symbol ?? "")|\(source?.currency ?? "")") { await read() }
        .sheet(isPresented: $editing) { NAVSourceSheet(instrument: instrument) }
    }

    func read() async {
        guard model.data.navSources[instrument.id] != nil else { return }
        let bars = (try? await model.bars(for: instrument)) ?? []
        await model.quality.readNAV(instrument, bars: bars)
    }
}

private struct NAVSourceSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let instrument: Instrument
    @State private var providerID = ""
    @State private var symbol = ""
    @State private var currency = ""

    var choices: [ProviderConfiguration] {
        model.data.providers.filter { $0.kind != ProviderRegistry.demo && $0.kind != ProviderRegistry.command }
    }

    var body: some View {
        NavigationStack {
            Form {
                Picker("NAV from", selection: $providerID) {
                    ForEach(choices) { Text($0.name).tag($0.id) }
                }
                TextField("Symbol there", text: $symbol).textInputAutocapitalization(.never).autocorrectionDisabled()
                TextField("NAV currency (\(instrument.currency) if empty)", text: $currency).textInputAutocapitalization(.characters)
                if model.data.navSources[instrument.id] != nil {
                    Button("Remove the NAV Source", role: .destructive) {
                        model.quality.setNAVSource(instrument, nil)
                        dismiss()
                    }
                }
            }
            .navigationTitle("NAV source")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let c = currency.trimmingCharacters(in: .whitespaces).uppercased()
                        model.quality.setNAVSource(instrument, NAVSource(providerID: providerID, symbol: symbol.trimmingCharacters(in: .whitespaces),
                                                                         currency: c.isEmpty ? nil : c))
                        dismiss()
                    }
                    .disabled(providerID.isEmpty || symbol.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
        .onAppear {
            let s = model.data.navSources[instrument.id]
            providerID = s?.providerID ?? choices.first { $0.kind == ProviderRegistry.customHTTP }?.id ?? choices.first?.id ?? ""
            symbol = s?.symbol ?? ""
            currency = s?.currency ?? ""
        }
    }
}
