// SPDX-License-Identifier: Apache-2.0
// A watchlist with the latest quotes from each instrument's data provider.
import ShareWatchingCore
import SwiftUI

struct WatchlistView: View {
    @Environment(PhoneModel.self) private var model
    var id: UUID

    var body: some View {
        let list = model.data.watchlists.first { $0.id == id }
        List {
            if let list {
                PriceProblems(providerIDs: Set(list.items.map { model.priceSource($0.instrument).providerID }))
                Section {
                    if list.items.isEmpty {
                        Text("Nothing on this list. Add symbols on the Mac.").foregroundStyle(.secondary)
                    }
                    ForEach(list.items) { item in
                        NavigationLink(value: ChartRef(id: item.id)) { QuoteRow(inst: item.instrument) }
                    }
                }
            } else {
                Text("This watchlist was removed on another device.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle(list?.name ?? "Watchlist")
        .refreshesAll()
    }
}

struct QuoteRow: View {
    @Environment(PhoneModel.self) private var model
    var inst: Instrument
    var body: some View {
        let q = model.quotes[inst.id]
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(inst.symbol).font(.headline)
                Text(inst.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let q {
                    Text("\(Fmt.price(q.price)) \(inst.currency)").monospacedDigit()
                    Text(Fmt.percent(q.changePercent)).font(.caption).monospacedDigit().foregroundStyle(Fmt.color(q.changePercent))
                } else {
                    Text("unavailable").foregroundStyle(.secondary)
                }
            }
        }
    }
}
