// SPDX-License-Identifier: Apache-2.0
import ShareWatchingCore
import SwiftUI

struct SearchSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var providerID = ""
    @State private var query = ""
    @State private var results: [Instrument] = []
    @State private var error: String?
    @State private var searching = false
    @State private var listID: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Add Symbol").font(.title2.bold())
            HStack {
                Picker("Provider", selection: $providerID) {
                    ForEach(model.data.providers) { Text($0.name).tag($0.id) }
                }
                .frame(width: 280)
                Picker("To", selection: $listID) {
                    ForEach(model.data.watchlists) { Text($0.name).tag(Optional($0.id)) }
                }
                .frame(width: 200)
            }
            HStack {
                TextField("Search by symbol or name, or type an exact symbol", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { Task { await search() } }
                Button("Search") { Task { await search() } }.disabled(searching)
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            List(results) { inst in
                HStack {
                    VStack(alignment: .leading) {
                        Text(inst.symbol).bold()
                        Text([inst.name, inst.exchange, inst.type, inst.currency].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Add") { model.add(inst, to: listID); dismiss() }
                }
            }
            .overlay { if searching { ProgressView() } }
            HStack {
                Button("Add “\(query.uppercased())” as typed") { addTyped() }
                    .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty)
                    .help("For providers without search, or symbols search does not find")
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
        .onAppear {
            providerID = model.data.activeProviderID
            listID = model.data.watchlists.first?.id
        }
    }

    func search() async {
        error = nil
        searching = true
        defer { searching = false }
        do {
            let p = try model.provider(providerID)
            guard p.capabilities.search else {
                error = "This provider has no search: add the symbol as typed."
                return
            }
            results = try await p.search(query)
            if results.isEmpty { error = "Nothing found." }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func addTyped() {
        let s = query.trimmingCharacters(in: .whitespaces)
        model.add(Instrument(symbol: s, name: "", providerID: providerID), to: listID)
        dismiss()
    }
}
