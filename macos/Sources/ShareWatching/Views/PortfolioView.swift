// SPDX-License-Identifier: Apache-2.0
import AppKit
import ShareWatchingCore
import SwiftUI
import UniformTypeIdentifiers

struct PortfolioView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: Trade?
    @State private var message: String?

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            switch model.positions {
            case .failure(let e):
                Label(e.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            case .success(let positions):
                summary(positions)
                positionsTable(positions.filter { $0.quantity > 0 || $0.realised != 0 })
            }
            HStack {
                Text("Transactions").font(.headline)
                Spacer()
                Picker("Cost method", selection: $model.data.costMethod) {
                    ForEach(CostMethod.allCases) { Text($0.rawValue).tag($0) }
                }
                .frame(width: 220)
            }
            transactionsTable
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(16)
        .navigationTitle("Portfolio")
        .toolbar {
            ToolbarItemGroup {
                Button { editing = newTransaction() } label: { Label("Add Transaction", systemImage: "plus.circle") }
                Button("Import CSV…") { importCSV() }
                Button("Export CSV…") { exportCSV() }
            }
        }
        .sheet(item: $editing) { t in
            TransactionEditor(transaction: t) { saved in
                if let i = model.data.transactions.firstIndex(where: { $0.id == saved.id }) { model.data.transactions[i] = saved }
                else { model.data.transactions.append(saved) }
            }
        }
    }

    func newTransaction() -> Trade {
        var inst: Instrument?
        if case .instrument(let id) = model.selection { inst = model.instrument(id) }
        inst = inst ?? model.allItems.first?.instrument
        return Trade(date: .now, kind: .buy,
                           instrument: inst ?? Instrument(symbol: "", providerID: model.data.activeProviderID),
                           quantity: 1, price: inst.flatMap { model.quotes[$0.id]?.price } ?? 0)
    }

    /// Totals in the base currency: values at today's rate, costs at each trade's date.
    func summary(_ positions: [Position]) -> some View {
        let base = model.baseLedger
        let basePositions: [String: Position] = (try? base.ledger.get()).map { Dictionary(uniqueKeysWithValues: $0.positions.map { ($0.id, $0) }) } ?? [:]
        let priced = positions.filter { $0.quantity > 0 && model.quotes[$0.id] != nil && !base.missing.contains($0.id) }
        let value = priced.compactMap { p in p.marketValue(model.quotes[p.id]?.price).flatMap { model.toBase($0, p.instrument.currency) } }.reduce(0, +)
        let cost = priced.map { basePositions[$0.id]?.costBasis ?? $0.costBasis }.reduce(0, +)
        let realised = positions.filter { !base.missing.contains($0.id) }.map { basePositions[$0.id]?.realised ?? $0.realised }.reduce(0, +)
        let missing = positions.filter { $0.quantity > 0 && model.quotes[$0.id] == nil }.count
        let s = model.baseSign + " "
        return HStack(spacing: 28) {
            stat("Market value", s + Fmt.money(value))
            stat("Cost", s + Fmt.money(cost))
            stat("Unrealised", s + Fmt.money(value - cost), Fmt.color(value - cost))
            stat("Realised", s + Fmt.money(realised), Fmt.color(realised))
            VStack(alignment: .leading, spacing: 2) {
                if missing > 0 {
                    Label("\(missing) without a price: not in the totals", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
                if !base.missing.isEmpty {
                    Label("\(base.missing.count) in a currency without an exchange rate: not in the totals", systemImage: "exclamationmark.circle")
                        .foregroundStyle(.orange)
                }
                if !model.foreignCurrencies.isEmpty, model.data.convertCurrencies {
                    Text("Other currencies converted at ECB rates: values at today's, costs at each trade's date.").foregroundStyle(.secondary)
                }
            }
            .font(.caption)
        }
    }

    func stat(_ label: String, _ value: String, _ color: Color = .primary) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.title3.monospacedDigit()).foregroundStyle(color)
        }
    }

    func positionsTable(_ positions: [Position]) -> some View {
        Table(positions) {
            TableColumn("Symbol") { p in Text(p.instrument.symbol).bold() }
            TableColumn("Quantity") { p in Text(p.quantity.formatted()).monospacedDigit() }
            TableColumn("Avg cost") { p in Text(Fmt.price(p.averageCost)).monospacedDigit() }
            TableColumn("Price") { p in Text(model.quotes[p.id].map { Fmt.price($0.price) } ?? "—").monospacedDigit() }
            TableColumn("Value") { p in Text(p.marketValue(model.quotes[p.id]?.price).map(Fmt.money) ?? "—").monospacedDigit() }
            TableColumn("Value in \(model.data.baseCurrency)") { p in
                Text(p.marketValue(model.quotes[p.id]?.price).flatMap { model.toBase($0, p.instrument.currency) }.map { model.baseSign + " " + Fmt.money($0) } ?? "—")
                    .monospacedDigit()
            }
            TableColumn("Unrealised") { p in
                let price = model.quotes[p.id]?.price
                Text([p.unrealised(price).map(Fmt.money), p.unrealisedPercent(price).map(Fmt.percent)].compactMap { $0 }.joined(separator: "  "))
                    .foregroundStyle(Fmt.color(p.unrealised(price))).monospacedDigit()
            }
            TableColumn("Realised") { p in Text(Fmt.money(p.realised)).foregroundStyle(Fmt.color(p.realised)).monospacedDigit() }
        }
        .frame(minHeight: 160)
    }

    var transactionsTable: some View {
        Table(model.data.transactions.sorted { $0.date > $1.date }) {
            TableColumn("Date") { t in Text(t.date.formatted(date: .abbreviated, time: .omitted)) }
            TableColumn("Kind") { t in Text(t.kind.rawValue) }
            TableColumn("Symbol") { t in Text(t.instrument.symbol) }
            TableColumn("Quantity") { t in Text(t.kind == .dividend ? "" : t.quantity.formatted()).monospacedDigit() }
            TableColumn("Price / amount") { t in Text(Fmt.price(t.price)).monospacedDigit() }
            TableColumn("Fees") { t in Text(Fmt.money(t.fees)).monospacedDigit() }
            TableColumn("Note") { t in Text(t.note) }
        }
        .contextMenu(forSelectionType: Trade.ID.self) { ids in
            if let id = ids.first, let t = model.data.transactions.first(where: { $0.id == id }) {
                Button("Edit…") { editing = t }
                Button("Delete", role: .destructive) { model.data.transactions.removeAll { ids.contains($0.id) } }
            }
        } primaryAction: { ids in
            editing = model.data.transactions.first { ids.contains($0.id) }
        }
    }

    func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "transactions.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PortfolioMath.exportCSV(model.data.transactions).write(to: url, atomically: true, encoding: .utf8)
            message = "Exported \(model.data.transactions.count) transactions."
        } catch { message = error.localizedDescription }
    }

    func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let txs = try PortfolioMath.importCSV(String(contentsOf: url, encoding: .utf8))
            model.data.transactions += txs
            message = "Imported \(txs.count) transactions."
        } catch { message = error.localizedDescription }
    }
}

struct TransactionEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var transaction: Trade
    var onSave: (Trade) -> Void

    var body: some View {
        Form {
            Picker("Kind", selection: $transaction.kind) {
                ForEach(Trade.Kind.allCases) { Text($0.rawValue).tag($0) }
            }
            Picker("Symbol", selection: $transaction.instrument) {
                ForEach(instruments, id: \.self) { Text("\($0.symbol)  (\(model.config($0.providerID)?.name ?? $0.providerID))").tag($0) }
            }
            DatePicker("Date", selection: $transaction.date, displayedComponents: .date)
            if transaction.kind != .dividend {
                TextField("Quantity", value: $transaction.quantity, format: .number)
            }
            TextField(transaction.kind == .dividend ? "Amount" : "Price per unit", value: $transaction.price, format: .number)
            TextField("Fees", value: $transaction.fees, format: .number)
            if transaction.kind == .buy {
                TextField("Tax basis per unit (optional)", value: $transaction.taxBasis, format: .number)
                Text("For capital gains tax: for shares bought before 2026, the value on 31 Dec 2025 if it is higher than what you paid.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            TextField("Note", text: $transaction.note)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(transaction); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(transaction.instrument.symbol.isEmpty || (transaction.kind != .dividend && transaction.quantity <= 0))
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    var instruments: [Instrument] {
        var seen = Set<String>(), out: [Instrument] = []
        for i in model.allItems.map(\.instrument) + model.data.transactions.map(\.instrument) + [transaction.instrument]
            where !i.symbol.isEmpty && seen.insert(i.id).inserted { out.append(i) }
        return out
    }
}
