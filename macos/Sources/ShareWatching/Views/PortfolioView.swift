// SPDX-License-Identifier: Apache-2.0
import AppKit
import ShareWatchingCore
import SwiftUI
import UniformTypeIdentifiers

struct PortfolioView: View {
    @Environment(AppModel.self) private var model
    @State private var selectedTrades = Set<Trade.ID>()
    @State private var editing: Trade?
    @State private var message: String?
    @State private var splitSuggestions: [Trade]?
    @State private var checkingSplits = false
    @AppStorage("portfolioPane") private var pane = "positions"

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 12) {
            switch model.positions {
            case .failure(let e):
                Label(e.localizedDescription, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            case .success(let positions):
                summary(positions)
                Picker("", selection: $pane) {
                    Text("Positions").tag("positions")
                    Text("Allocation").tag("allocation")
                    Text("Asset Mix & Risk").tag("risk")
                    Text("X-ray").tag("xray")
                    Text("Stress test").tag("stress")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                if pane == "allocation" {
                    AllocationView()
                } else if pane == "risk" {
                    RiskView()
                } else if pane == "xray" {
                    XRayView()
                } else if pane == "stress" {
                    StressView()
                } else {
                    positionsTable(positions.filter { $0.quantity > 0 || $0.realised != 0 })
                }
            }
            // The transactions stay under the positions; the allocation pane needs the room.
            if pane == "positions" || (try? model.positions.get()) == nil {
                HStack {
                    Text("Transactions").font(.headline)
                    Spacer()
                    Picker("Cost method", selection: $model.data.costMethod) {
                        ForEach(CostMethod.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .frame(width: 220)
                }
                transactionsTable
            }
            if let message { Text(message).font(.caption).foregroundStyle(.secondary) }
        }
        .padding(16)
        .navigationTitle("Portfolio")
        .toolbar {
            ToolbarItemGroup {
                Button { editing = newTransaction() } label: { Label("Add Transaction", systemImage: "plus.circle") }
                Button(checkingSplits ? "Checking…" : "Check for Splits") { checkSplits() }
                    .disabled(checkingSplits || model.data.transactions.isEmpty)
                    .help("Asks the data provider for share splits since you bought (one request per holding)")
                Button("Import CSV…") { importCSV() }
                Button("Export CSV…") { exportCSV() }
            }
        }
        .sheet(isPresented: Binding(get: { splitSuggestions != nil }, set: { if !$0 { splitSuggestions = nil } })) {
            SplitSuggestions(suggestions: splitSuggestions ?? []) { model.data.transactions += $0 }
        }
        .sheet(item: $editing) { t in
            TransactionEditor(transaction: t) { saved in
                if let i = model.data.transactions.firstIndex(where: { $0.id == saved.id }) { model.data.transactions[i] = saved }
                else { model.data.transactions.append(saved) }
            }
        }
    }

    func checkSplits() {
        checkingSplits = true
        Task {
            let r = await model.findSplits()
            checkingSplits = false
            if r.suggestions.isEmpty {
                message = "No new splits found." + (r.errors.isEmpty ? "" : " " + r.errors.joined(separator: "; "))
            } else {
                message = r.errors.isEmpty ? nil : r.errors.joined(separator: "; ")
                splitSuggestions = r.suggestions
            }
        }
    }

    func newTransaction() -> Trade {
        var inst: Instrument?
        if case .instrument(let id) = model.selection { inst = model.instrument(id) }
        inst = inst ?? model.allItems.first?.instrument
        return Trade(date: .now, kind: .buy,
                           instrument: inst ?? Instrument(symbol: "", providerID: model.data.activeProviderID),
                           quantity: 1, price: inst.flatMap { model.quotes[$0.id]?.price } ?? 0, broker: model.defaultBank)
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
        let cash = model.cashBalances
        return HStack(spacing: 28) {
            if cash.hasAccount {
                stat("Total", cash.base.map { s + Fmt.money(value + $0) } ?? "—")
                stat("Cash", cash.base.map { s + Fmt.money($0) } ?? "—", (cash.base ?? 0) < 0 ? .red : .primary)
                    .help(cash.byCurrency.sorted { $0.key < $1.key }.map { "\($0.key) \(Fmt.money($0.value))" }.joined(separator: "\n"))
            }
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
                if case let f = model.feesWithoutRate, !f.isEmpty {
                    Label("Fees on \(f.joined(separator: ", ")) counted in the listing's currency: no \(model.data.baseCurrency) rate", systemImage: "exclamationmark.circle")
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
        Table(model.data.transactions.sorted { $0.date > $1.date }, selection: $selectedTrades) {
            TableColumn("Date") { t in Text(t.date.formatted(date: .abbreviated, time: .omitted)) }
            TableColumn("Kind") { t in Text(t.kind.rawValue) }
            TableColumn("Symbol") { t in Text(t.instrument.isCash ? "Cash (\(t.instrument.currency))" : t.instrument.symbol) }
            TableColumn("Quantity") { t in
                Text(t.kind.isAmount ? "" : t.kind == .split ? "×" + t.quantity.formatted() : t.quantity.formatted()).monospacedDigit()
            }
            TableColumn("Price / amount") { t in Text(t.kind == .split ? "" : Fmt.price(t.price)).monospacedDigit() }
            TableColumn("Fees") { t in Text(Fmt.money(t.fees)).monospacedDigit() }
            TableColumn("Bank or broker") { t in Text(t.broker.map { model.data.bank($0)?.name ?? $0 } ?? "—").foregroundStyle(t.broker == nil ? .secondary : .primary) }
            TableColumn("Note") { t in Text(t.note) }
        }
        .contextMenu(forSelectionType: Trade.ID.self) { ids in
            if let id = ids.first, let t = model.data.transactions.first(where: { $0.id == id }) {
                Button("Edit…") { editing = t }
                Menu("Bank or Broker") {
                    ForEach(model.data.tariffs) { b in
                        Button(b.name) { setBank(b.id, ids) }
                    }
                    Divider()
                    Button("Not Said") { setBank(nil, ids) }
                }
                Button("Delete", role: .destructive) { model.data.transactions.removeAll { ids.contains($0.id) } }
            }
        } primaryAction: { ids in
            editing = model.data.transactions.first { ids.contains($0.id) }
        }
        .onDeleteCommand {
            model.data.transactions.removeAll { selectedTrades.contains($0.id) }
            selectedTrades = []
        }
    }

    /// Marks the transactions as bought, sold or kept at a bank.
    func setBank(_ bank: String?, _ ids: Set<Trade.ID>) {
        for i in model.data.transactions.indices where ids.contains(model.data.transactions[i].id) {
            model.data.transactions[i].broker = bank
        }
    }

    func exportCSV() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = "transactions.csv"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            // By name, unless two banks share it (then by id, so they don't swap on reading back).
            let names = Dictionary(grouping: model.data.tariffs, by: { $0.name.lowercased() })
            try PortfolioMath.exportCSV(model.data.transactions, brokerName: { id in
                model.data.bank(id).flatMap { names[$0.name.lowercased()]?.count == 1 ? $0.name : nil }
            }).write(to: url, atomically: true, encoding: .utf8)
            message = "Exported \(model.data.transactions.count) transactions."
        } catch { message = error.localizedDescription }
    }

    func importCSV() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let txs = try PortfolioMath.importCSV(String(contentsOf: url, encoding: .utf8))
            // Importing the same file twice must not double every holding.
            // Banks by name or id, for the rows kept; one not in the list yet is added to it.
            let new = txs.filter { t in !model.data.transactions.contains { PortfolioMath.sameTrade($0, t) } }.map { t in
                var t = t
                t.broker = t.broker.map(model.resolveBank)
                return t
            }
            model.data.transactions += new
            message = "Imported \(new.count) transactions" + (new.count < txs.count ? " (\(txs.count - new.count) already there)." : ".")
        } catch { message = error.localizedDescription }
    }
}

struct TransactionEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var transaction: Trade
    var onSave: (Trade) -> Void
    /// The security before the kind was switched to a cash kind, to put back when it is switched back.
    @State private var lastSecurity: Instrument?

    var body: some View {
        Form {
            Picker("Kind", selection: Binding(get: { transaction.kind }, set: { k in
                let wasCash = transaction.kind.isCash
                transaction.kind = k
                // Cash entries belong to a cash account, not to a security.
                if k.isCash && !wasCash {
                    lastSecurity = transaction.instrument
                    transaction.instrument = .cash(model.data.baseCurrency)
                    transaction.quantity = 1
                } else if !k.isCash && wasCash {
                    transaction.instrument = lastSecurity ?? instruments.first ?? Instrument(symbol: "", providerID: model.data.activeProviderID)
                }
                if k == .split { transaction.price = 0; transaction.fees = 0; if transaction.quantity == 1 { transaction.quantity = 2 } }
                if k == .sell, let b = model.bankOfBuys(transaction.instrument) { transaction.broker = b }
            })) {
                ForEach(Trade.Kind.allCases) { Text($0.rawValue).tag($0) }
            }
            if transaction.kind.isCash {
                Picker("Currency", selection: Binding(get: { transaction.instrument.currency }, set: { transaction.instrument = .cash($0) })) {
                    ForEach(Array(Set(Currencies.common + [transaction.instrument.currency])).sorted(), id: \.self) { Text($0).tag($0) }
                }
            } else {
                // By id: the same symbol can come with more or fewer details (read back from CSV).
                Picker("Symbol", selection: Binding(get: { transaction.instrument.id },
                                                    set: { id in
                    if let i = instruments.first(where: { $0.id == id }) {
                        transaction.instrument = i
                        if transaction.kind == .sell, let b = model.bankOfBuys(i) { transaction.broker = b }
                    }
                })) {
                    ForEach(instruments) { Text("\($0.symbol)  (\(model.config($0.providerID)?.name ?? $0.providerID))").tag($0.id) }
                }
            }
            DatePicker("Date", selection: $transaction.date, displayedComponents: .date)
            if transaction.kind == .split {
                TextField("New units per old unit", value: $transaction.quantity, format: .number)
                Text("2 for a 2-for-1 split, 0.1 for a 1-for-10 reverse split. The cost stays the same; units and cost per unit change.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                if !transaction.kind.isAmount {
                    TextField("Quantity", value: $transaction.quantity, format: .number)
                }
                TextField(transaction.kind.isAmount ? "Amount" : "Price per unit", value: $transaction.price, format: .number)
                if transaction.kind != .deposit && transaction.kind != .withdrawal {
                    TextField(transaction.kind == .interest || transaction.kind == .dividend ? "Withholding tax and fees"
                              : transaction.kind == .buy || transaction.kind == .sell ? "Fees (\(model.data.baseCurrency), from the account)" : "Fees",
                              value: $transaction.fees, format: .number)
                }
            }
            if transaction.kind == .buy {
                TextField("Tax basis per unit (optional)", value: $transaction.taxBasis, format: .number)
                Text("For capital gains tax: for shares bought before 2026, the value on 31 Dec 2025 if it is higher than what you paid.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if transaction.kind.isCash {
                Text("Cash moves on the account: buys, sells and dividends also move it, in the listing's currency.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Bank or broker", selection: Binding(get: { transaction.broker ?? "" }, set: { transaction.broker = $0.isEmpty ? nil : $0 })) {
                Text("Not said").tag("")
                ForEach(model.data.tariffs) { Text($0.name).tag($0.id) }
                if let b = transaction.broker, model.data.bank(b) == nil { Text(b).tag(b) }
            }
            TextField("Note", text: $transaction.note)
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") { onSave(transaction); dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(transaction.instrument.symbol.isEmpty || (!transaction.kind.isAmount && transaction.quantity <= 0))
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    var instruments: [Instrument] {
        var seen = Set<String>(), out: [Instrument] = []
        for i in model.allItems.map(\.instrument) + model.data.transactions.map(\.instrument) + [transaction.instrument]
            where !i.symbol.isEmpty && !i.isCash && seen.insert(i.id).inserted { out.append(i) }
        return out
    }
}

/// Splits the provider reported that the portfolio doesn't have yet: tick the ones to add.
struct SplitSuggestions: View {
    @Environment(\.dismiss) private var dismiss
    var suggestions: [Trade]
    var onAdd: ([Trade]) -> Void
    @State private var picked: Set<UUID> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Splits found").font(.title3.bold())
            Text("These splits happened after you bought and aren't in your transactions. Adding one changes the units held and the cost per unit; the total cost stays the same.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ForEach(suggestions) { t in
                Toggle(isOn: Binding(get: { picked.contains(t.id) }, set: { if $0 { picked.insert(t.id) } else { picked.remove(t.id) } })) {
                    Text("\(t.instrument.symbol): \(t.note.replacingOccurrences(of: " from the provider's corporate actions", with: "")) on \(t.date.formatted(date: .abbreviated, time: .omitted))")
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Add \(picked.count)") { onAdd(suggestions.filter { picked.contains($0.id) }); dismiss() }
                    .keyboardShortcut(.defaultAction).disabled(picked.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear { picked = Set(suggestions.map(\.id)) }
    }
}
