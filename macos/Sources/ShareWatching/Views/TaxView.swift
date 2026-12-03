// SPDX-License-Identifier: Apache-2.0
// Capital gains tax tracker: realised gains per year against the exemption, and how much of
// each holding can still be sold this year without paying tax.
import ShareWatchingCore
import SwiftUI

struct TaxView: View {
    @Environment(AppModel.self) private var model
    @State private var startProblems: [String] = []
    @State private var fetchingStart = false
    var year: Int { Calendar.utcGregorian.component(.year, from: .now) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Belgian capital gains tax is in euro: foreign trades at each trade date's rate.
                let euro = model.ledger(in: "EUR")
                if !euro.missing.isEmpty {
                    let syms = euro.missing.compactMap { model.instrument($0)?.symbol ?? $0.split(separator: ":").last.map(String.init) }.sorted()
                    Label("Not converted to euro (no exchange rate, or currency conversion is off in Settings): \(syms.joined(separator: ", ")). "
                          + "Their gains are counted as if they were in euro, so the figures below are not right.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                switch euro.ledger {
                case .failure(let e):
                    Label(e.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                case .success(let ledger):
                    let years = CapitalGainsTax.years(ledger.sales, rules: model.data.taxRules, through: year)
                    if let now = years.last { thisYear(now, ledger) }
                    yearsTable(years)
                    startValues
                    salesList(ledger)
                }
                notes
            }
            .padding(16)
        }
        .navigationTitle("Capital gains tax")
        .task { await fetchStart() }
    }

    func fetchStart() async {
        fetchingStart = true
        defer { fetchingStart = false }
        startProblems = await model.fetchTaxStartValues()
    }

    /// Holdings bought before the tax began, with their value then (the acquisition value).
    @ViewBuilder var startValues: some View {
        let held = model.heldAtTaxStart.sorted { $0.symbol < $1.symbol }
        if !held.isEmpty {
            @Bindable var model = model
            let fixed = model.ownBasisBeforeTaxStart
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Value on 31 December 2025").font(.headline)
                    if fetchingStart { ProgressView().controlSize(.small) }
                }
                Text("For units bought before 2026 the tax counts from this value. For sales up to 2030 your purchase price is used instead when it was higher. Your bank's statement of 31 December 2025 shows the value it uses: enter it here if it differs.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                    ForEach(held) { inst in
                        let v = model.data.taxStartValues[inst.id]
                        GridRow {
                            Text(inst.symbol).bold()
                            TextField("Value", value: Binding<Double?>(
                                get: { v?.price },
                                set: { new in
                                    // Confirming the field without a change leaves the value's source as it is.
                                    if let new, let old = model.data.taxStartValues[inst.id]?.price, abs(new - old) < 1e-9 { return }
                                    if let new, new > 0 { model.data.taxStartValues[inst.id] = TaxStartValue(price: new, manual: true) }
                                    else { model.data.taxStartValues[inst.id] = nil }
                                }), format: .number.precision(.fractionLength(0...4)))
                                .frame(width: 110).multilineTextAlignment(.trailing).monospacedDigit()
                            Text(inst.currency).foregroundStyle(.secondary)
                            Group {
                                if let buys = fixed[inst.id] {
                                    HStack {
                                        Text("\(buys.count == 1 ? "A buy has" : "\(buys.count) buys have") its own tax basis (Portfolio), which counts instead; a higher purchase price then doesn't.")
                                        Button("Use It as This Value") { model.moveOwnBasisToStartValue(inst.id) }
                                            .controlSize(.small)
                                            .help("Clears the tax basis of these buys and enters it here, so a higher purchase price counts for sales up to 2030.")
                                    }
                                } else if let v, v.manual {
                                    HStack {
                                        Text("Entered by you.")
                                        Button("Use the data provider's close") {
                                            model.data.taxStartValues[inst.id] = nil
                                            Task { await fetchStart() }
                                        }.controlSize(.small)
                                    }
                                } else if let v {
                                    Text("Close of \(v.date?.formatted(date: .abbreviated, time: .omitted) ?? "the last trading day") from the data provider."
                                         + (model.splitsSinceTaxStart(inst.id) ? " There was a split since: check it is the price per unit before the split." : ""))
                                } else if model.config(inst.providerID)?.kind == ProviderRegistry.demo {
                                    Text("Demo prices are made up: enter the value from your bank's statement.")
                                } else {
                                    Text("Not known: the purchase price counts. Enter the value from your bank's statement.")
                                }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                ForEach(startProblems, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            }
        }
    }

    func thisYear(_ y: TaxYear, _ ledger: Ledger) -> some View {
        let rules = model.data.taxRules
        return VStack(alignment: .leading, spacing: 10) {
            Text(String(y.year)).font(.title2.bold())
            HStack(spacing: 28) {
                stat("Net realised gain", y.net)
                stat("Allowance", y.exemption)
                stat("Allowance left", y.headroom, .green)
                stat("Tax due", CapitalGainsTax.tax(y, rules: rules), y.taxable > 0 ? .red : .primary)
                stat("Withheld by brokers", CapitalGainsTax.withheld(y, rules: rules))
            }
            if y.gains > 0 {
                let refund = max(0, CapitalGainsTax.withheld(y, rules: rules) - CapitalGainsTax.tax(y, rules: rules))
                Text("About € \(Fmt.money(refund)) of what was withheld comes back through your \(String(y.year)) tax return.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text("Tax-free selling left this year").font(.headline).padding(.top, 6)
            let held = ledger.positions.filter { $0.quantity > 0 }
            if held.isEmpty {
                Text("No holdings in the portfolio yet. Add your buys under Portfolio.").foregroundStyle(.secondary)
            } else {
                Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                    GridRow {
                        Text("Holding").gridColumnAlignment(.leading)
                        Text("Units"); Text("Price"); Text("Gain if all sold"); Text("Tax-free units"); Text("≈ value")
                    }
                    .font(.caption.bold()).foregroundStyle(.secondary)
                    ForEach(held) { p in
                        let lots = ledger.openLots[p.id] ?? []
                        let price = model.quotes[p.id].flatMap { model.convert($0.price, from: p.instrument.currency, to: "EUR") }
                        GridRow {
                            Text(p.instrument.symbol).bold().gridColumnAlignment(.leading)
                            Text(p.quantity.formatted())
                            Text(price.map(Fmt.price) ?? "—")
                            if let price {
                                let g = CapitalGainsTax.gain(selling: p.quantity, at: price, lots: lots)
                                let units = CapitalGainsTax.taxFreeUnits(lots: lots, price: price, headroom: y.headroom)
                                Text("€ " + Fmt.money(g)).foregroundStyle(Fmt.color(g))
                                Text(units.formatted())
                                Text("€ " + Fmt.money(units * price))
                            } else {
                                Text("—"); Text("—"); Text("—")
                            }
                        }
                        .monospacedDigit()
                    }
                }
                Text("Each holding on its own uses the whole allowance left; selling several shares it between them. Units sell oldest first.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    func stat(_ label: String, _ v: Double, _ color: Color = .primary) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text("€ " + Fmt.money(v)).font(.title3.monospacedDigit()).foregroundStyle(color)
        }
    }

    func yearsTable(_ years: [TaxYear]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("By year").font(.headline)
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 4) {
                GridRow {
                    Text("Year").gridColumnAlignment(.leading)
                    Text("Gains"); Text("Losses"); Text("Net"); Text("Allowance"); Text("Taxable"); Text("Tax")
                }
                .font(.caption.bold()).foregroundStyle(.secondary)
                ForEach(years.reversed()) { y in
                    GridRow {
                        Text(String(y.year)).gridColumnAlignment(.leading)
                        Text(Fmt.money(y.gains)); Text(Fmt.money(y.losses)); Text(Fmt.money(y.net))
                        Text(Fmt.money(y.exemption)); Text(Fmt.money(y.taxable))
                        Text(Fmt.money(CapitalGainsTax.tax(y, rules: model.data.taxRules))).bold()
                    }
                    .monospacedDigit()
                }
            }
        }
    }

    @ViewBuilder func salesList(_ ledger: Ledger) -> some View {
        let sales = ledger.sales.filter { Calendar.utcGregorian.component(.year, from: $0.date) >= model.data.taxRules.firstYear }
        if !sales.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Sales since \(String(model.data.taxRules.firstYear))").font(.headline)
                ForEach(Array(sales.reversed().enumerated()), id: \.offset) { _, s in
                    HStack {
                        Text(s.date.formatted(date: .abbreviated, time: .omitted)).frame(width: 110, alignment: .leading)
                        Text("\(s.instrument.symbol) × \(s.quantity.formatted())").frame(width: 200, alignment: .leading)
                        Text("taxable gain € \(Fmt.money(s.taxableGain))").foregroundStyle(Fmt.color(s.taxableGain))
                    }
                    .monospacedDigit()
                }
            }
        }
    }

    var notes: some View {
        let r = model.data.taxRules
        return VStack(alignment: .leading, spacing: 4) {
            Text("How this is worked out").font(.headline)
            Text("• \(Int(r.rate * 100))% on the net realised gain of a calendar year above an allowance of € \(Fmt.money(r.baseExemption)) per taxpayer (\(r.taxpayers) on this account), from \(String(r.firstYear)).")
            Text("• An unused allowance carries forward by up to € \(Fmt.money(r.carryForwardPerYear)) a year, to at most € \(Fmt.money(r.maxExemption)). Losses offset gains in the same year.")
            Text("• Gains use the portfolio's cost method (\(model.data.costMethod.rawValue)), with buy and sell fees included.")
            Text("• Shares bought before 2026: only the gain after 31 December 2025 is taxed (the value above; a higher purchase price counts for sales up to 2030). A buy's own \"Tax basis\" in Portfolio overrides both.")
            Text("• These rules are new and modelled here as stated; change them in Settings → Costs & Taxes, and check with FOD Financiën or your bank. Not tax advice.")
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}
