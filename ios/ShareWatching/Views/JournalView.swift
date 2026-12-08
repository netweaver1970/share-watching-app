// SPDX-License-Identifier: Apache-2.0
// The decision journal: read what you wrote (on any device) and write a new entry, which syncs
// back to the Mac.
import ShareWatchingCore
import SwiftUI

struct JournalView: View {
    @Environment(PhoneModel.self) private var model
    @State private var writing = false
    @State private var filter = "all"

    var body: some View {
        let all = model.data.journal.sorted { $0.date > $1.date }
        let stats = JournalStats.summary(model.data.journal) { model.quotes[$0]?.price }
        List {
            if all.isEmpty {
                ContentUnavailableView("No entries yet", systemImage: "book.closed",
                                       description: Text("Write down why you buy, sell or hold, and what would change your mind."))
            } else {
                Section {
                    Picker("Show", selection: $filter) {
                        Text("All").tag("all")
                        Text("Look back (\(stats.due))").tag("due")
                        Text("Not looked back").tag("open")
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    if stats.priced > 0 {
                        Text("Of \(stats.priced) buy\(stats.priced == 1 ? "" : "s") with a price now, \(stats.higher) \(stats.higher == 1 ? "is" : "are") higher than when you wrote. A short time says little about a decision.")
                    }
                }
            }
            let due = all.filter { $0.due() }
            if filter != "open", !due.isEmpty {
                Section("Time to look back") { rows(due) }
            }
            if filter != "due" {
                let rest = all.filter { !$0.due() && (filter == "all" || $0.reviewed == nil) }
                if !rest.isEmpty {
                    Section { rows(rest) } header: { if !due.isEmpty { Text("Entries") } }
                }
            } else if due.isEmpty, !all.isEmpty {
                Text("Nothing to look back on yet.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Journal")
        .toolbar {
            Button { writing = true } label: { Label("New Entry", systemImage: "square.and.pencil") }
        }
        .sheet(isPresented: $writing) { NewJournalEntry(preset: nil) }
        .refreshesAll()
    }

    func rows(_ entries: [JournalEntry]) -> some View {
        ForEach(entries) { e in
            NavigationLink { JournalDetail(id: e.id) } label: { JournalRow(e: e) }
                .swipeActions {
                    Button(role: .destructive) { model.data.deleteJournal(e.id) } label: { Label("Delete", systemImage: "trash") }
                }
        }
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
    @Environment(\.dismiss) private var dismiss
    var id: UUID
    @State private var lookingBack = ""
    @State private var editing = false
    @State private var confirmDelete = false

    var body: some View {
        if let e = model.data.journal.first(where: { $0.id == id }) {
            form(e)
        } else {
            ContentUnavailableView("Entry removed", systemImage: "book.closed")
        }
    }

    func form(_ e: JournalEntry) -> some View {
        Form {
            Section {
                LabeledContent("Kind", value: e.kind.rawValue)
                if !e.symbol.isEmpty { LabeledContent("Instrument", value: e.name.isEmpty ? e.symbol : "\(e.symbol) · \(e.name)") }
                LabeledContent("Written", value: e.date.formatted(date: .long, time: .shortened))
                if let p = e.price { LabeledContent("Price then", value: Fmt.price(p)) }
                if let pid = e.instrumentID, let now = model.quotes[pid]?.price { LabeledContent("Price now", value: Fmt.price(now)) }
                if let pid = e.instrumentID, let c = e.change(now: model.quotes[pid]?.price) {
                    LabeledContent("Since") { Text(Fmt.percent(c)).foregroundStyle(Fmt.color(c)) }
                }
                if e.reviewed == nil, let r = e.reviewDate { LabeledContent("Look back on", value: r.formatted(date: .abbreviated, time: .omitted)) }
            }
            if !e.why.isEmpty { Section("Why") { Text(e.why).textSelection(.enabled) } }
            if !e.changeMind.isEmpty { Section("What would change my mind") { Text(e.changeMind).textSelection(.enabled) } }
            if let r = e.reviewed {
                Section("Looking back, \(r.formatted(date: .abbreviated, time: .omitted))") {
                    Text(e.lookingBack.isEmpty ? "–" : e.lookingBack).textSelection(.enabled)
                }
            } else if e.due() {
                Section {
                    TextField("What you think now", text: $lookingBack, axis: .vertical).lineLimit(3...8)
                    Button("Done") { model.data.reviewJournal(id, lookingBack: lookingBack) }
                        .disabled(lookingBack.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    Button("Later (1 month)") { model.data.postponeJournal(id) }
                } header: {
                    Text("Time to look back")
                } footer: {
                    Text("Was the reason right? Did what would change your mind happen?")
                }
            }
        }
        .navigationTitle(e.symbol.isEmpty ? "Entry" : e.symbol)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button { editing = true } label: { Label("Edit", systemImage: "pencil") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Delete", systemImage: "trash") }
                } label: { Label("More", systemImage: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $editing) { NewJournalEntry(preset: nil, editing: e) }
        .confirmationDialog("Delete this entry?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { model.data.deleteJournal(id); dismiss() }
        } message: {
            Text("On every device.")
        }
    }
}

struct NewJournalEntry: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var preset: Instrument?
    /// An entry to change, instead of writing a new one.
    var editing: JournalEntry? = nil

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
                    .onChange(of: instrumentID) { _, now in
                        // Editing keeps the price written then, until another instrument is picked.
                        if editing == nil || now != (editing?.instrumentID ?? "") { fillPrice() }
                    }
                    TextField("Price", text: $price).keyboardType(.decimalPad)
                }
                Section("Why") {
                    TextField("Why you buy, sell or hold", text: $why, axis: .vertical).lineLimit(3...8)
                }
                Section("What would change my mind") {
                    TextField("Optional", text: $changeMind, axis: .vertical).lineLimit(2...6)
                }
                if editing == nil {
                    Picker("Look back in", selection: $reviewMonths) {
                        Text("Never").tag(0)
                        ForEach(JournalEntry.reviewMonths, id: \.self) { Text("\($0) month\($0 == 1 ? "" : "s")").tag($0) }
                    }
                }
            }
            .navigationTitle(editing == nil ? "New Entry" : "Edit Entry")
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
                if let e = editing {
                    kind = e.kind
                    instrumentID = e.instrumentID ?? ""
                    price = e.price.map { String(format: $0 >= 1 ? "%.2f" : "%.4f", $0) } ?? ""
                    why = e.why
                    changeMind = e.changeMind
                } else if let preset {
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
        if var e = editing {
            e.kind = kind
            e.setInstrument(inst, price: p)
            e.why = why.trimmingCharacters(in: .whitespacesAndNewlines)
            e.changeMind = changeMind.trimmingCharacters(in: .whitespacesAndNewlines)
            model.data.saveJournal(e)
            dismiss()
            return
        }
        let e = JournalEntry(kind: kind, instrument: inst, price: p, why: why.trimmingCharacters(in: .whitespacesAndNewlines),
                             changeMind: changeMind.trimmingCharacters(in: .whitespacesAndNewlines),
                             reviewDate: reviewMonths > 0 ? JournalEntry.reviewDate(months: reviewMonths) : nil)
        model.addJournal(e)
        dismiss()
    }
}
