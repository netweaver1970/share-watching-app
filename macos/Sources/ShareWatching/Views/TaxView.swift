// SPDX-License-Identifier: Apache-2.0
// Capital gains tax tracker: realised gains per year against the exemption, and how much of
// each holding can still be sold this year without paying tax.
import ShareWatchingCore
import SwiftUI

struct TaxView: View {
    @Environment(AppModel.self) private var model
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
                    salesList(ledger)
                }
                notes
            }
            .padding(16)
        }
        .navigationTitle("Capital gains tax")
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
            Text("• Shares bought before \(String(r.firstYear)): only the gain after 31 Dec \(String(r.firstYear - 1)) is taxed. Enter that day's value as the buy's \"Tax basis\" in Portfolio.")
            Text("• These rules are new and modelled here as stated; change them in Settings → Costs & Taxes, and check with FOD Financiën or your bank. Not tax advice.")
        }
        .font(.callout).foregroundStyle(.secondary)
    }
}
