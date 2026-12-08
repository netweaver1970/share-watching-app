// SPDX-License-Identifier: Apache-2.0
// The decision journal: why you bought or sold and what would change your mind, written when you
// decide (on the order ticket, or here for an order placed elsewhere), and a look back later with
// what the price did since.
import ShareWatchingCore
import SwiftUI

struct JournalView: View {
    @Environment(AppModel.self) private var model
    @State private var editing: JournalEntry?
    @State private var filter = "all"

    var entries: [JournalEntry] {
        let all = model.data.journal.sorted { $0.date > $1.date }
        switch filter {
        case "due": return all.filter { $0.due() }
        case "open": return all.filter { $0.reviewed == nil }
        default: return all
        }
    }

    var body: some View {
        let s = JournalStats.summary(model.data.journal) { model.quotes[$0]?.price }
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Journal").font(.title2.bold())
                Text("Write down why you buy or sell, and what would make you change your mind. After a while the app asks you to look back, next to what the price did since. Over time your own patterns show: what you got right, and what you decided on a feeling.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Picker("", selection: $filter) {
                        Text("All (\(s.written))").tag("all")
                        Text("To look back on (\(s.due))").tag("due")
                        Text("Not looked back on").tag("open")
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    Button { editing = JournalEntry(kind: .buy, instrument: model.currentInstrument, price: nil, why: "") } label: {
                        Label("New Entry", systemImage: "square.and.pencil")
                    }
                }
                if s.priced > 0 {
                    Text("Of \(s.priced) buy\(s.priced == 1 ? "" : "s") with a price now, \(s.higher) \(s.higher == 1 ? "is" : "are") higher than when you wrote. A short time says little about a decision.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if entries.isEmpty {
                    ContentUnavailableView(filter == "due" ? "Nothing to look back on" : "No entries yet", systemImage: "book.closed",
                                           description: Text("Add one here, or fill in \"Why\" on the order ticket."))
                }
                ForEach(entries) { e in
                    EntryCard(entry: e, edit: { editing = e })
                }
                Text("Your notes stay on this Mac, in the app's data file. Not financial advice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: 820, alignment: .leading)
        }
        .navigationTitle("Journal")
        .sheet(item: $editing) { e in JournalEditor(entry: e) }
    }
}

private struct EntryCard: View {
    @Environment(AppModel.self) private var model
    let entry: JournalEntry
    var edit: () -> Void
    @State private var lookingBack = ""

    var body: some View {
        let now = entry.instrumentID.flatMap { model.quotes[$0]?.price }
        let ch = entry.change(now: now)
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(entry.kind.rawValue).font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(color.opacity(0.15), in: Capsule()).foregroundStyle(color)
                Text(entry.symbol.isEmpty ? "General" : entry.symbol).bold()
                Text(entry.date.formatted(date: .abbreviated, time: .omitted)).foregroundStyle(.secondary)
                Spacer()
                if let p = entry.price {
                    Text("then \(Fmt.price(p))" + (now.map { ", now \(Fmt.price($0))" } ?? "")).foregroundStyle(.secondary)
                    if let ch {
                        Text((ch >= 0 ? "+" : "") + ch.formatted(.number.precision(.fractionLength(1))) + "%").foregroundStyle(Fmt.color(ch))
                    }
                }
            }
            .monospacedDigit()
            if !entry.why.isEmpty { labeled("Why", entry.why) }
            if !entry.changeMind.isEmpty { labeled("Would change my mind", entry.changeMind) }
            if let r = entry.reviewed {
                labeled("Looking back, \(r.formatted(date: .abbreviated, time: .omitted))", entry.lookingBack.isEmpty ? "–" : entry.lookingBack)
            } else if entry.due() {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Time to look back: was the reason right? Did what would change your mind happen?").font(.callout.bold()).foregroundStyle(.orange)
                    TextField("What you think now", text: $lookingBack, axis: .vertical).lineLimit(2...5)
                    HStack {
                        Button("Done") { review(lookingBack) }.disabled(lookingBack.trimmingCharacters(in: .whitespaces).isEmpty)
                        Button("Later (1 month)") { postpone() }
                    }
                    .controlSize(.small)
                }
            } else if let d = entry.reviewDate {
                Text("Look back on \(d.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        .contextMenu {
            Button("Edit…", action: edit)
            Button("Delete", role: .destructive) { model.data.journal.removeAll { $0.id == entry.id } }
        }
        .onTapGesture(count: 2, perform: edit)
    }

    var color: Color {
        switch entry.kind {
        case .buy: .green
        case .sell: .red
        case .hold: .blue
        case .note: .secondary
        }
    }

    func labeled(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    func review(_ text: String) {
        guard let i = model.data.journal.firstIndex(where: { $0.id == entry.id }) else { return }
        model.data.journal[i].reviewed = .now
        model.data.journal[i].lookingBack = text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func postpone() {
        guard let i = model.data.journal.firstIndex(where: { $0.id == entry.id }) else { return }
        model.data.journal[i].reviewDate = JournalEntry.reviewDate(months: 1)
    }
}

struct JournalEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var entry: JournalEntry
    @State private var months: Int? = 3
    @State private var instrumentID: String = ""

    var isNew: Bool { !model.data.journal.contains { $0.id == entry.id } }

    var body: some View {
        Form {
            Picker("Kind", selection: $entry.kind) { ForEach(JournalEntry.Kind.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            Picker("About", selection: $instrumentID) {
                Text("Nothing in particular").tag("")
                ForEach(model.knownInstruments) { Text("\($0.symbol) · \($0.name)").tag($0.id) }
            }
            TextField("Why", text: $entry.why, prompt: Text("The reason, in your own words"), axis: .vertical).lineLimit(2...6)
            TextField("Would change my mind", text: $entry.changeMind, prompt: Text("e.g. the fund's costs rise, or I need the money sooner"), axis: .vertical)
                .lineLimit(1...4)
            if isNew {
                Picker("Look back in", selection: $months) {
                    Text("Don't ask").tag(Int?.none)
                    ForEach(JournalEntry.reviewMonths, id: \.self) { Text("\($0) month\($0 == 1 ? "" : "s")").tag(Int?.some($0)) }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear { instrumentID = entry.instrumentID ?? "" }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "Add" : "Save") { save() }
                    .disabled(entry.why.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
    }

    func save() {
        if (entry.instrumentID ?? "") != instrumentID {
            let inst = model.knownInstruments.first { $0.id == instrumentID }
            entry.instrumentID = inst?.id
            entry.symbol = inst?.symbol ?? ""
            entry.name = inst?.name ?? ""
            entry.price = inst.flatMap { model.quotes[$0.id]?.price }
        }
        if isNew {
            if entry.price == nil, let id = entry.instrumentID { entry.price = model.quotes[id]?.price }
            entry.reviewDate = JournalEntry.reviewDate(months: months, from: entry.date)
            model.data.journal.insert(entry, at: 0)
        } else if let i = model.data.journal.firstIndex(where: { $0.id == entry.id }) {
            model.data.journal[i] = entry
        }
        dismiss()
    }
}

// MARK: stress test

struct StressView: View {
    @Environment(AppModel.self) private var model
    /// Daily prices: the funds' own, and the proxy indexes', by id.
    @State private var own: [String: [Bar]] = [:]
    @State private var index: [String: [Bar]] = [:]
    @State private var loading = false
    @State private var withCash = true

    var funds: [(Instrument, Double)] { model.heldInstruments.filter { !$0.0.isCash && $0.1 > 0 } }

    var body: some View {
        let cash = model.cashBalances
        let cashValue = cash.hasAccount ? model.cashInBase(cash.byCurrency).total : 0
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("Your portfolio as it is now, replayed through past market falls: each fund moves as its own price did then, or, when it is too young, as the index it follows.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if cashValue > 0 { Toggle("Count the cash account (\(Fmt.money(cashValue))) as unchanged", isOn: $withCash) }
                if loading { ProgressView("Loading price histories…").controlSize(.small) }
                if funds.isEmpty {
                    Text("No funds or shares held yet: the stress test replays the portfolio, so it needs holdings (from your transactions).")
                        .foregroundStyle(.secondary).padding(.vertical, 8)
                } else {
                    ForEach(StressScenario.all) { s in
                        card(s, cash: withCash ? cashValue : 0)
                    }
                }
                Text("A replay of the past with today's mix, not a forecast: the next fall will be different. Prices only (dividends paid out are not included). Not financial advice.")
                    .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
        }
        .task(id: funds.map(\.0.id)) { await load() }
    }

    func holdings(for s: StressScenario, cash: Double) -> [StressHolding] {
        var out: [StressHolding] = funds.map { inst, value in
            let mine = own[inst.id] ?? []
            if let first = mine.first, first.time <= s.start { return StressHolding(id: inst.id, value: value, bars: mine) }
            if let p = StressTest.proxy(for: inst), let b = index[p] {
                return StressHolding(id: inst.id, value: value, bars: b, proxy: MarketIndex.resolve(p)?.name ?? p)
            }
            return StressHolding(id: inst.id, value: value, bars: mine)
        }
        if cash > 0 { out.append(StressHolding(id: "cash", value: cash, bars: [], isCash: true)) }
        return out
    }

    @ViewBuilder func card(_ s: StressScenario, cash: Double) -> some View {
        let r = StressTest.run(s, holdings: holdings(for: s, cash: cash))
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(s.name).font(.headline)
                Text(s.about).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let r {
                    Text(r.fall.formatted(.number.precision(.fractionLength(1))) + "%").font(.title3.bold()).foregroundStyle(r.fall < -0.05 ? .red : .secondary)
                }
            }
            if let r {
                Text("\(Fmt.money(r.covered)) would have gone down to \(Fmt.money(r.covered + r.fallValue)) (\(Fmt.money(r.fallValue))), lowest on \(r.trough.formatted(date: .abbreviated, time: .omitted)). "
                     + (r.recovered.map { "Back at the start value on \($0.formatted(date: .abbreviated, time: .omitted)), \(r.monthsToRecover ?? 0) months after the low." } ?? (r.fall < -0.05 ? "Not back at the start value within the prices loaded." : "")))
                    .font(.callout).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                if !r.proxies.isEmpty {
                    Text("Moved with an index (the fund didn't exist yet): " + r.proxies.sorted { $0.key < $1.key }.map { "\(model.instrument($0.key)?.symbol ?? $0.key) as \($0.value)" }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                if !r.missing.isEmpty {
                    Text("Left out, no prices that far back: " + r.missing.map { model.instrument($0)?.symbol ?? $0 }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.orange)
                }
            } else if !loading {
                Text("No prices reach back to \(s.start.formatted(.dateTime.month(.abbreviated).year())) for your funds or the indexes they follow.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }

    func load() async {
        loading = true
        defer { loading = false }
        for (inst, _) in funds where own[inst.id] == nil {
            own[inst.id] = (try? await model.dailyBars(inst)) ?? []
        }
        guard let anchor = funds.first?.0 else { return }
        for p in Set(funds.compactMap { StressTest.proxy(for: $0.0) }) where index[p] == nil {
            index[p] = (try? await model.indexBars(p, interval: .d1, for: anchor).bars) ?? []
        }
    }
}
