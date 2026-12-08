// SPDX-License-Identifier: Apache-2.0
// What you hold, valued at the latest prices in the base currency (ECB rates for other listings).
import ShareWatchingCore
import SwiftUI

struct PortfolioView: View {
    @Environment(PhoneModel.self) private var model

    var body: some View {
        let s = model.summary
        let base = model.data.baseCurrency
        List {
            if let e = s.error {
                Label(e, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            }
            Section {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Total value").font(.caption).foregroundStyle(.secondary)
                    Text(Fmt.money(s.total, base)).font(.largeTitle.bold()).monospacedDigit()
                    if s.cost > 0 {
                        let gain = s.holdings.compactMap(\.gain).reduce(0, +)
                        let pricedCost = s.holdings.filter { $0.value != nil }.map(\.cost).reduce(0, +)
                        HStack {
                            Text(Fmt.money(gain, base)).foregroundStyle(Fmt.color(gain))
                            Text(Fmt.percent(pricedCost > 0 ? gain / pricedCost * 100 : nil)).foregroundStyle(Fmt.color(gain))
                            Text("on what you hold").foregroundStyle(.secondary)
                        }
                        .font(.callout).monospacedDigit()
                    }
                    if s.unpriced > 0 {
                        Text("\(s.unpriced) holding\(s.unpriced == 1 ? "" : "s") without a price: counted at cost.")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                .padding(.vertical, 4)
            }
            PriceProblems(providerIDs: Set(s.holdings.map { model.priceSource($0.position.instrument).providerID }))
            Section("Holdings") {
                if s.holdings.isEmpty {
                    Text("No holdings yet. Add your transactions below, here or on the Mac.")
                        .foregroundStyle(.secondary)
                }
                ForEach(s.holdings) { h in
                    NavigationLink(value: ChartRef(id: h.id)) { HoldingRow(h: h, base: base) }
                }
            }
            if !s.cash.isEmpty {
                Section("Cash") {
                    ForEach(s.cash, id: \.currency) { c in
                        LabeledContent(c.currency, value: Fmt.money(c.amount, c.currency)).monospacedDigit()
                    }
                }
            }
            Section {
                NavigationLink { TransactionsView() } label: {
                    LabeledContent("Transactions", value: "\(model.data.transactions.count)")
                }
            }
        }
        .navigationTitle("Portfolio")
        .refreshesAll()
    }
}

struct HoldingRow: View {
    var h: PhoneModel.Holding
    var base: String
    var body: some View {
        let inst = h.position.instrument
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(inst.symbol).font(.headline)
                Text(inst.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Text("\(Fmt.quantity(h.position.quantity)) × \(Fmt.price(h.price)) \(inst.currency)")
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.money(h.value ?? h.cost, base)).monospacedDigit()
                    .foregroundStyle(h.value == nil ? .secondary : .primary)
                Text(Fmt.percent(h.gainPercent)).font(.caption).monospacedDigit().foregroundStyle(Fmt.color(h.gain))
            }
        }
    }
}
