// SPDX-License-Identifier: Apache-2.0
// A watchlist with the latest quotes from each instrument's data provider: add symbols, reorder or
// remove them, rename or delete the list. Changes sync to the Mac like everything else.
import ShareWatchingCore
import SwiftUI

struct WatchlistView: View {
    @Environment(PhoneModel.self) private var model
    var id: UUID
    @State private var adding = false
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var editMode: EditMode = .inactive

    var body: some View {
        let list = model.data.watchlists.first { $0.id == id }
        List {
            if let list {
                PriceProblems(providerIDs: Set(list.items.map { model.priceSource($0.instrument).providerID }))
                Section {
                    if list.items.isEmpty {
                        Button { adding = true } label: { Label("Add a Symbol", systemImage: "plus") }
                    }
                    ForEach(list.items) { item in
                        NavigationLink(value: ChartRef(id: item.id)) { QuoteRow(inst: item.instrument) }
                    }
                    .onMove { from, to in
                        guard let i = model.data.watchlists.firstIndex(where: { $0.id == id }) else { return }
                        model.data.watchlists[i].items.move(fromOffsets: from, toOffset: to)
                    }
                    .onDelete { offsets in
                        let ids = offsets.map { list.items[$0].id }
                        for itemID in ids { model.data.removeFromWatchlist(itemID, list: id) }
                    }
                }
            } else {
                Text("This watchlist was removed.").foregroundStyle(.secondary)
            }
        }
        .environment(\.editMode, $editMode)
        .navigationTitle(list?.name ?? "Watchlist")
        .toolbar {
            if list != nil {
                ToolbarItem(placement: .primaryAction) {
                    Button { adding = true } label: { Label("Add Symbol", systemImage: "plus") }
                }
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button { withAnimation { editMode = editMode.isEditing ? .inactive : .active } } label: {
                            Label(editMode.isEditing ? "Done Editing" : "Reorder or Remove", systemImage: "arrow.up.arrow.down")
                        }
                        Button { newName = list?.name ?? ""; renaming = true } label: { Label("Rename", systemImage: "pencil") }
                        if model.data.watchlists.count > 1 {
                            Button(role: .destructive) { confirmDelete = true } label: { Label("Delete Watchlist", systemImage: "trash") }
                        }
                    } label: { Label("More", systemImage: "ellipsis.circle") }
                }
                if editMode.isEditing {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { withAnimation { editMode = .inactive } } }
                }
            }
        }
        .sheet(isPresented: $adding) { AddSymbolSheet(listID: id) }
        .alert("Rename Watchlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { model.data.renameWatchlist(id, to: newName) }
        }
        .confirmationDialog("Delete “\(list?.name ?? "")”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Watchlist", role: .destructive) { model.data.deleteWatchlist(id) }
        } message: {
            Text("On every device. Symbols you hold stay in the portfolio.")
        }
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
                    HStack(spacing: 4) {
                        if let f = model.fxFactor(inst.currency), f != 1 {
                            Text("≈ \(Fmt.money(q.price * f, model.data.baseCurrency))").foregroundStyle(.secondary)
                        }
                        Text(Fmt.percent(q.changePercent)).foregroundStyle(Fmt.color(q.changePercent))
                    }
                    .font(.caption).monospacedDigit()
                } else {
                    Text("unavailable").foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// Search a data provider and add a symbol, or add it as typed (providers without search).
struct AddSymbolSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var listID: UUID
    @State private var providerID = ""
    @State private var query = ""
    @State private var results: [Instrument] = []
    @State private var message: String?
    @State private var searching = false
    @State private var noSearch = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Provider", selection: $providerID) {
                        ForEach(model.addableProviders) { Text($0.name).tag($0.id) }
                    }
                    Picker("Add to", selection: $listID) {
                        ForEach(model.data.watchlists) { Text($0.name).tag($0.id) }
                    }
                }
                if let message {
                    Text(message).foregroundStyle(.secondary)
                }
                if !results.isEmpty {
                    Section("Found") {
                        ForEach(results) { inst in
                            let on = isOnList(inst)
                            Button { add(inst) } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(inst.symbol).font(.headline)
                                        Text([inst.name, inst.exchange, inst.type, inst.currency].filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: on ? "checkmark.circle.fill" : "plus.circle")
                                        .foregroundStyle(on ? Color.green : Color.accentColor)
                                }
                            }
                            .tint(.primary)
                            .disabled(on)
                        }
                    }
                }
                let typed = query.trimmingCharacters(in: .whitespaces)
                if !typed.isEmpty {
                    Section {
                        Button("Add “\(typed.uppercased())” as Typed") {
                            add(Instrument(symbol: typed, name: "", providerID: providerID))
                        }
                    } footer: {
                        Text(noSearch ? "This provider has no search: use its exact symbol."
                                      : "For a symbol search doesn't find. Use the provider's exact symbol.")
                    }
                }
            }
            .overlay { if searching { ProgressView() } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Symbol or name")
            .textInputAutocapitalization(.characters)
            .autocorrectionDisabled()
            .onSubmit(of: .search) { Task { await search() } }
            .onChange(of: providerID) { results = []; message = nil; noSearch = false }
            .navigationTitle("Add Symbol")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear {
                if providerID.isEmpty {
                    let ids = model.addableProviders.map(\.id)
                    providerID = ids.contains(model.data.activeProviderID) ? model.data.activeProviderID : (ids.first ?? "")
                }
            }
        }
    }

    func isOnList(_ inst: Instrument) -> Bool {
        model.data.watchlists.first { $0.id == listID }?.items.contains { $0.id == inst.id } ?? false
    }

    func add(_ inst: Instrument) {
        model.add(inst, to: listID)
        message = "Added \(inst.symbol) to \(model.data.watchlists.first { $0.id == listID }?.name ?? "the watchlist")."
    }

    func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        message = nil
        searching = true
        defer { searching = false }
        do {
            guard let found = try await model.search(q, providerID: providerID) else {
                noSearch = true
                results = []
                return
            }
            noSearch = false
            results = found
            if found.isEmpty { message = "Nothing found." }
        } catch {
            results = []
            message = PhoneModel.explain(error, model.config(providerID))
        }
    }
}
