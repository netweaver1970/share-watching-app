// SPDX-License-Identifier: Apache-2.0
// Order cost calculator: what a buy or sell of an amount costs at each broker, with the Belgian
// stock exchange tax, currency conversion and spread, plus the capital gains tax a sale triggers.
import ShareWatchingCore
import SwiftUI

struct CostView: View {
    @Environment(AppModel.self) private var model
    @State var instrument: Instrument?
    @State private var side: OrderSide = .buy
    @State private var byUnits = false
    @State private var amount: Double = 10_000
    @State private var units: Double = 100
    var compact = false

    var price: Double? { instrument.flatMap { model.quotes[$0.id]?.price } }
    var orderAmount: Double? {
        byUnits ? price.map { $0 * units } : amount
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if !compact { Text("Order costs").font(.title2.bold()) }
                inputs
                if let inst = instrument, let amt = orderAmount, amt > 0 {
                    comparison(inst, amt)
                    if side == .sell { saleTax(inst, amt) }
                    instrumentSettings(inst)
                } else if instrument != nil {
                    Text("Waiting for a price to turn units into an amount…").foregroundStyle(.secondary)
                }
                Text("Figures are estimates from the tariffs in Settings → Costs & Taxes; check them against your broker's current sheet before ordering. Not financial advice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(compact ? 0 : 16)
        }
        .navigationTitle("Order costs")
        .onAppear { if instrument == nil { instrument = model.knownInstruments.first } }
    }

    var inputs: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            GridRow {
                Text("ETF")
                Picker("", selection: $instrument) {
                    ForEach(model.knownInstruments) { i in
                        Text("\(i.symbol)  \(i.name)").tag(Optional(i))
                    }
                }
                .labelsHidden().frame(maxWidth: 420)
            }
            GridRow {
                Text("Order")
                Picker("", selection: $side) { ForEach(OrderSide.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 160)
            }
            GridRow {
                Text("Size")
                HStack {
                    Picker("", selection: $byUnits) { Text("Amount (\(Currencies.symbol(instrument?.currency ?? "EUR")))").tag(false); Text("Units").tag(true) }
                        .pickerStyle(.segmented).labelsHidden().frame(width: 180)
                    if byUnits {
                        TextField("Units", value: $units, format: .number).frame(width: 100)
                        if let a = orderAmount { Text("≈ \(Fmt.money(a)) at \(Fmt.price(price ?? 0))").foregroundStyle(.secondary) }
                    } else {
                        TextField("Amount", value: $amount, format: .number).frame(width: 120)
                        if let p = price, p > 0 { Text("≈ \((amount / p).formatted(.number.precision(.fractionLength(1)))) units at \(Fmt.price(p))").foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }

    func comparison(_ inst: Instrument, _ amt: Double) -> some View {
        let info = model.data.costInfo(for: inst)
        let rows = model.data.tariffs.map { t in
            (t, CostCalculator.cost(amount: amt, side: side, symbol: inst.symbol, currency: inst.currency, tariff: t, info: info))
        }
        let cheapest = rows.filter { $0.1.complete }.min { $0.1.total < $1.1.total }?.0.id
        func money(_ v: Double?) -> String { v.map { "€ " + Fmt.money($0) } ?? "?" }
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(side.rawValue) \(Fmt.money(amt)) of \(inst.symbol) on \(Venue.of(inst.symbol).rawValue)").font(.headline)
            Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow {
                    Text("Broker").gridColumnAlignment(.leading)
                    Text("Commission"); Text("Stock exchange tax"); Text("Currency"); Text("Spread (½)"); Text("Total"); Text("% of order")
                }
                .font(.caption.bold()).foregroundStyle(.secondary)
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach(rows, id: \.0.id) { t, c in
                    GridRow {
                        HStack(spacing: 4) {
                            Text(t.name).fontWeight(t.id == cheapest ? .bold : .regular)
                            if t.id == cheapest { Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).help("Cheapest complete estimate") }
                        }
                        .gridColumnAlignment(.leading)
                        Text(money(c.commission))
                        Text(money(c.tob))
                        Text(money(c.fx))
                        Text(money(c.spread))
                        Text((c.complete ? "" : "≥ ") + money(c.total)).bold()
                        Text((c.total / amt * 100).formatted(.number.precision(.fractionLength(2))) + "%")
                    }
                    .monospacedDigit()
                }
            }
            let notes = Array(Set(rows.flatMap(\.1.notes))).sorted()
            ForEach(notes, id: \.self) { n in
                Label(n, systemImage: "info.circle").font(.caption).foregroundStyle(.orange)
            }
            if side == .buy {
                Text("Selling later costs commission, stock exchange tax and spread again, plus capital gains tax on the gain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder func saleTax(_ inst: Instrument, _ amt: Double) -> some View {
        // Belgian tax is in euro: the euro ledger (trades at their dates' rates) and today's price in euro.
        let euro = model.ledger(in: "EUR")
        let lots = (try? euro.ledger.get())?.openLots[inst.id]
        let eurPrice = price.flatMap { model.convert($0, from: inst.currency, to: "EUR") }
        if lots != nil && (euro.missing.contains(inst.id) || (price != nil && eurPrice == nil)) {
            Label("No exchange rate from \(inst.currency) to euro (or currency conversion is off in Settings): the capital gains tax can't be estimated.",
                  systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        } else if case .success(let ledger) = euro.ledger, let lots, let native = price, native > 0, let p = eurPrice {
            let held = lots.map(\.quantity).reduce(0, +)
            // The order amount is in the listing's currency.
            let qty = min(held, byUnits ? units : amt / native)
            let gain = CapitalGainsTax.gain(selling: qty, at: p, lots: lots)
            let year = Calendar.utcGregorian.component(.year, from: .now)
            let ty = CapitalGainsTax.years(ledger.sales, rules: model.data.taxRules, through: year).last
            // Other sales without a euro rate leave the allowance used so far unknown: assume none left.
            let allKnown = euro.missing.isEmpty
            let headroom = allKnown ? ty?.headroom ?? 0 : 0
            let taxable = max(0, gain - headroom)
            VStack(alignment: .leading, spacing: 4) {
                Text("Capital gains tax on this sale").font(.headline)
                if qty < (byUnits ? units : amt / native) - 1e-9 {
                    Label("You hold \(held.formatted()) units: the tax below is for those.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Text("Gain on these units (oldest first): € \(Fmt.money(gain))")
                if allKnown {
                    Text("Tax-free allowance left in \(String(year)): € \(Fmt.money(headroom))")
                } else {
                    Label("Some trades have no euro rate, so the allowance left in \(String(year)) is unknown: the tax below assumes none.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                Text("Tax due after the allowance: € \(Fmt.money(taxable * model.data.taxRules.rate))").bold()
                if gain > 0 {
                    Text("Your broker withholds € \(Fmt.money(gain * model.data.taxRules.rate)) at the sale; what the allowance covers comes back through your tax return.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .monospacedDigit()
        } else {
            Text("No holding of \(inst.symbol) in the portfolio: no capital gains tax to estimate.").foregroundStyle(.secondary)
        }
    }

    func instrumentSettings(_ inst: Instrument) -> some View {
        let info = model.costInfo(inst)
        return VStack(alignment: .leading, spacing: 6) {
            Text("\(inst.symbol) settings").font(.headline)
            Picker("Stock exchange tax", selection: info.tob) {
                ForEach(TOBCategory.allCases) { Text($0.rawValue).tag($0) }
            }
            .frame(maxWidth: 520)
            HStack {
                Toggle("I checked this class", isOn: info.tobVerified)
                Link("Open Curvo's TOB checker", destination: URL(string: "https://curvo.eu/etf-tob-checker")!)
            }
            HStack {
                Text("Assumed bid–ask spread")
                TextField("", value: info.spreadPercent, format: .number).frame(width: 60)
                Text("%  (you pay about half of it on each order)").foregroundStyle(.secondary)
            }
        }
    }
}
