// SPDX-License-Identifier: Apache-2.0
// The transactions behind the portfolio: add one right after an order at the bank, change or
// delete one, and import or export them as CSV (the same file the Mac reads and writes).
import ShareWatchingCore
import SwiftUI
import UniformTypeIdentifiers

struct TransactionsView: View {
    @Environment(PhoneModel.self) private var model
    @State private var editing: Trade?
    @State private var importing = false
    @State private var message: String?

    var body: some View {
        @Bindable var model = model
        let all = model.data.transactions.sorted { $0.date > $1.date }
        List {
            if let message {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            if all.isEmpty {
                ContentUnavailableView("No transactions", systemImage: "list.bullet.rectangle",
                                       description: Text("Add your buys, sells, dividends and cash, or import a CSV."))
            }
            ForEach(all) { t in
                Button { editing = t } label: { TransactionRow(t: t) }
                    .tint(.primary)
                    .swipeActions {
                        Button(role: .destructive) { model.data.deleteTransactions([t.id]) } label: { Label("Delete", systemImage: "trash") }
                    }
            }
            if !all.isEmpty {
                Section {
                    Picker("Cost method", selection: $model.data.costMethod) {
                        ForEach(CostMethod.allCases) { Text($0.rawValue).tag($0) }
                    }
                }
            }
        }
        .navigationTitle("Transactions")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button { editing = model.data.newTransaction(nil, price: nil) } label: { Label("Add Transaction", systemImage: "plus") }
            }
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { importing = true } label: { Label("Import CSV…", systemImage: "square.and.arrow.down") }
                    ShareLink(item: CSVFile(text: model.data.transactionsCSV()),
                              preview: SharePreview("transactions.csv")) {
                        Label("Export CSV…", systemImage: "square.and.arrow.up")
                    }
                    .disabled(all.isEmpty)
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
        .sheet(item: $editing) { t in TransactionEditorSheet(transaction: t) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.commaSeparatedText, .plainText]) { result in
            importCSV(result)
        }
        .refreshesAll()
    }

    func importCSV(_ result: Result<URL, Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let r = try model.data.importTransactions(csv: String(contentsOf: url, encoding: .utf8))
            message = "Imported \(r.added) transaction\(r.added == 1 ? "" : "s")" + (r.added < r.read ? " (\(r.read - r.added) already there)." : ".")
        } catch {
            message = error.localizedDescription
        }
    }
}

struct TransactionRow: View {
    @Environment(PhoneModel.self) private var model
    var t: Trade
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(t.kind.rawValue).font(.caption.bold())
                    Text(t.instrument.isCash ? "Cash (\(t.instrument.currency))" : t.instrument.symbol).font(.headline)
                }
                Text([t.date.formatted(date: .abbreviated, time: .omitted),
                      t.broker.map { model.data.bank($0)?.name ?? $0 },
                      t.note.isEmpty ? nil : t.note].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(amount).monospacedDigit()
                if t.fees != 0 { Text("fees \(Fmt.price(t.fees))").font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            }
        }
    }

    var amount: String {
        switch t.kind {
        case .split: "× \(Fmt.quantity(t.quantity))"
        default: t.kind.isAmount ? Fmt.price(t.price) : "\(Fmt.quantity(t.quantity)) × \(Fmt.price(t.price))"
        }
    }
}

/// Add or change one transaction (the Mac's transaction editor, as a phone form).
struct TransactionEditorSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var transaction: Trade
    @State private var lastSecurity: Instrument?

    var isNew: Bool { !model.data.transactions.contains { $0.id == transaction.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Kind", selection: Binding(get: { transaction.kind }, set: { k in
                        transaction.switchKind(to: k, in: model.data, lastSecurity: &lastSecurity)
                    })) {
                        ForEach(Trade.Kind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    if transaction.kind.isCash {
                        Picker("Currency", selection: Binding(get: { transaction.instrument.currency }, set: { transaction.instrument = .cash($0) })) {
                            ForEach(Array(Set(Currencies.common + [transaction.instrument.currency])).sorted(), id: \.self) { Text($0).tag($0) }
                        }
                    } else {
                        Picker("Symbol", selection: Binding(get: { transaction.instrument.id }, set: { id in
                            if let i = instruments.first(where: { $0.id == id }) {
                                transaction.instrument = i
                                if transaction.kind == .sell, let b = model.data.bankOfBuys(i) { transaction.broker = b }
                                if isNew, transaction.kind == .buy || transaction.kind == .sell, let p = model.quotes[i.id]?.price { transaction.price = p }
                            }
                        })) {
                            if transaction.instrument.symbol.isEmpty { Text("Choose…").tag(transaction.instrument.id) }
                            ForEach(instruments) { Text("\($0.symbol) · \($0.name)").tag($0.id) }
                        }
                    }
                    DatePicker("Date", selection: $transaction.date, displayedComponents: .date)
                }
                Section {
                    if transaction.kind == .split {
                        number("New units per old unit", $transaction.quantity)
                    } else {
                        if !transaction.kind.isAmount { number("Quantity", $transaction.quantity) }
                        number(transaction.kind.isAmount ? "Amount" : "Price per unit", $transaction.price)
                        if transaction.kind != .deposit && transaction.kind != .withdrawal {
                            number(transaction.kind == .interest || transaction.kind == .dividend ? "Withholding tax and fees"
                                   : transaction.kind == .buy || transaction.kind == .sell ? "Fees (\(model.data.baseCurrency))" : "Fees",
                                   $transaction.fees)
                        }
                    }
                    if transaction.kind == .buy {
                        LabeledContent("Tax basis per unit") {
                            TextField("Optional", value: $transaction.taxBasis, format: .number)
                                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                        }
                    }
                } footer: {
                    if transaction.kind == .split {
                        Text("2 for a 2-for-1 split, 0.1 for a 1-for-10 reverse split. The cost stays the same; units and cost per unit change.")
                    } else if transaction.kind == .buy {
                        Text("Tax basis: for shares bought before 2026, the value on 31 Dec 2025 if it is higher than what you paid.")
                    } else if transaction.kind.isCash {
                        Text("Cash moves on the account: buys, sells and dividends also move it, in the listing's currency.")
                    }
                }
                Section {
                    Picker("Bank or broker", selection: Binding(get: { transaction.broker ?? "" }, set: { transaction.broker = $0.isEmpty ? nil : $0 })) {
                        Text("Not said").tag("")
                        ForEach(model.data.tariffs) { Text($0.name).tag($0.id) }
                        if let b = transaction.broker, model.data.bank(b) == nil { Text(b).tag(b) }
                    }
                    TextField("Note", text: $transaction.note)
                }
                if !isNew {
                    Section {
                        Button("Delete Transaction", role: .destructive) {
                            model.data.deleteTransactions([transaction.id])
                            dismiss()
                        }
                    }
                }
            }
            .keyboardDoneButton()
            .navigationTitle(isNew ? "New Transaction" : "Transaction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isNew ? "Add" : "Save") {
                        model.data.saveTransaction(transaction)
                        dismiss()
                    }
                    .disabled(!transaction.canSave)
                }
            }
        }
    }

    var instruments: [Instrument] { model.data.transactionInstruments(including: transaction.instrument) }

    func number(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField(title, value: value, format: .number)
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
        }
    }
}

/// The transactions CSV as a file for the share sheet (Save to Files, AirDrop, Mail…).
struct CSVFile: Transferable {
    var text: String
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { f in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("transactions.csv")
            try f.text.write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
