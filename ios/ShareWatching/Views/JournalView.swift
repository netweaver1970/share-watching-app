// SPDX-License-Identifier: Apache-2.0
// The decision journal: read what you wrote (on any device) and write a new entry, which syncs
// back to the Mac.
import ShareWatchingCore
import SwiftUI

struct JournalView: View {
    @Environment(PhoneModel.self) private var model
    @State private var writing = false

    var body: some View {
        List {
            let entries = model.data.journal.sorted { $0.date > $1.date }
            if entries.isEmpty {
                ContentUnavailableView("No entries yet", systemImage: "book.closed",
                                       description: Text("Write down why you buy, sell or hold, and what would change your mind."))
            }
            let due = entries.filter { $0.due() }
            if !due.isEmpty {
                Section("Time to look back") {
                    ForEach(due) { e in NavigationLink { JournalDetail(e: e) } label: { JournalRow(e: e) } }
                }
            }
            let rest = entries.filter { !$0.due() }
            if !rest.isEmpty {
                Section {
                    ForEach(rest) { e in NavigationLink { JournalDetail(e: e) } label: { JournalRow(e: e) } }
                } header: {
                    if !due.isEmpty { Text("Entries") }
                }
            }
        }
        .navigationTitle("Journal")
        .toolbar {
            Button { writing = true } label: { Label("New Entry", systemImage: "square.and.pencil") }
        }
        .sheet(isPresented: $writing) { NewJournalEntry(preset: nil) }
        .refreshesAll()
    }
}

struct JournalRow: View {
    @Environment(PhoneModel.self) private var model
    var e: JournalEntry
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(e.kind.rawValue).font(.caption.bold())
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Self.color(e.kind).opacity(0.18), in: Capsule())
                    .foregroundStyle(Self.color(e.kind))
                Text(e.symbol.isEmpty ? "General" : e.symbol).font(.headline)
                Spacer()
                Text(e.date.formatted(date: .abbreviated, time: .omitted)).font(.caption).foregroundStyle(.secondary)
            }
            if !e.why.isEmpty { Text(e.why).font(.callout).lineLimit(2) }
            if let id = e.instrumentID, let c = e.change(now: model.quotes[id]?.price) {
                Text("\(Fmt.percent(c)) since").font(.caption).foregroundStyle(Fmt.color(c)).monospacedDigit()
            }
        }
    }

    static func color(_ k: JournalEntry.Kind) -> Color {
        switch k {
        case .buy: .green
        case .sell: .red
        case .hold: .blue
        case .note: .gray
        }
    }
}

struct JournalDetail: View {
    @Environment(PhoneModel.self) private var model
    var e: JournalEntry
    var body: some View {
        Form {
            Section {
                LabeledContent("Kind", value: e.kind.rawValue)
                if !e.symbol.isEmpty { LabeledContent("Instrument", value: e.name.isEmpty ? e.symbol : "\(e.symbol) · \(e.name)") }
                LabeledContent("Written", value: e.date.formatted(date: .long, time: .shortened))
                if let p = e.price { LabeledContent("Price then", value: Fmt.price(p)) }
                if let id = e.instrumentID, let c = e.change(now: model.quotes[id]?.price) {
                    LabeledContent("Since") { Text(Fmt.percent(c)).foregroundStyle(Fmt.color(c)) }
                }
                if let r = e.reviewDate { LabeledContent("Look back on", value: r.formatted(date: .abbreviated, time: .omitted)) }
            }
            if !e.why.isEmpty { Section("Why") { Text(e.why) } }
            if !e.changeMind.isEmpty { Section("What would change my mind") { Text(e.changeMind) } }
            if e.reviewed != nil || !e.lookingBack.isEmpty {
                Section("Looking back") {
                    if let r = e.reviewed { Text(r.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary) }
                    Text(e.lookingBack)
                }
            }
        }
        .navigationTitle(e.symbol.isEmpty ? "Entry" : e.symbol)
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct NewJournalEntry: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var preset: Instrument?

    @State private var kind: JournalEntry.Kind = .note
    @State private var instrumentID: String = ""
    @State private var price = ""
    @State private var why = ""
    @State private var changeMind = ""
    @State private var reviewMonths = 0
    @State private var started = false

    var body: some View {
        NavigationStack {
            Form {
                Picker("Kind", selection: $kind) {
                    ForEach(JournalEntry.Kind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Section {
                    Picker("Instrument", selection: $instrumentID) {
                        Text("None").tag("")
                        ForEach(model.knownInstruments) { i in Text("\(i.symbol) · \(i.name)").tag(i.id) }
                    }
                    .onChange(of: instrumentID) { fillPrice() }
                    TextField("Price", text: $price).keyboardType(.decimalPad)
                }
                Section("Why") {
                    TextField("Why you buy, sell or hold", text: $why, axis: .vertical).lineLimit(3...8)
                }
                Section("What would change my mind") {
                    TextField("Optional", text: $changeMind, axis: .vertical).lineLimit(2...6)
                }
                Picker("Look back in", selection: $reviewMonths) {
                    Text("Never").tag(0)
                    ForEach(JournalEntry.reviewMonths, id: \.self) { Text("\($0) month\($0 == 1 ? "" : "s")").tag($0) }
                }
            }
            .navigationTitle("New Entry")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(why.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                guard !started else { return }
                started = true
                if let preset {
                    instrumentID = preset.id
                    kind = model.position(preset.id) == nil ? .note : .hold
                    fillPrice()
                }
            }
        }
    }

    func fillPrice() {
        price = (model.quotes[instrumentID]?.price).map { String(format: $0 >= 1 ? "%.2f" : "%.4f", $0) } ?? ""
    }

    func save() {
        let inst = instrumentID.isEmpty ? nil : model.instrument(instrumentID)
        let p = Double(price.replacingOccurrences(of: ",", with: ".").filter { "0123456789.".contains($0) })
        let e = JournalEntry(kind: kind, instrument: inst, price: p, why: why.trimmingCharacters(in: .whitespacesAndNewlines),
                             changeMind: changeMind.trimmingCharacters(in: .whitespacesAndNewlines),
                             reviewDate: reviewMonths > 0 ? JournalEntry.reviewDate(months: reviewMonths) : nil)
        model.addJournal(e)
        dismiss()
    }
}
