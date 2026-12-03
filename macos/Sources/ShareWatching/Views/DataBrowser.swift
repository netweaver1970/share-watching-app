// SPDX-License-Identifier: Apache-2.0
// The Data Browser: ask the local store like the EODHD API (eod, intraday, real-time, search, …)
// and see what is stored. Answers come only from this Mac: no request, no API call.
import ShareWatchingCore
import SwiftUI

struct DataBrowser: View {
    @Environment(AppModel.self) private var model
    @State private var query = LocalQuery.eod
    @State private var symbol = ""
    @State private var from = Calendar.current.date(byAdding: .day, value: -30, to: .now)!
    @State private var to = Date.now
    @State private var interval = BarInterval.m5
    @State private var output = ""
    @State private var entries: [BarCache.Entry] = []
    @State private var total = 0
    @State private var picked: Set<BarCache.Entry.ID> = []
    @State private var confirmClear = false

    var body: some View {
        VSplitView {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Picker("", selection: $query) { ForEach(LocalQuery.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().frame(width: 170)
                    TextField(query.prompt, text: $symbol).onSubmit { Task { await run() } }
                    if query.needsDates {
                        DatePicker("from", selection: $from, displayedComponents: .date).fixedSize()
                        DatePicker("to", selection: $to, displayedComponents: .date).fixedSize()
                    }
                    if query == .intraday {
                        Picker("", selection: $interval) {
                            ForEach(BarInterval.allCases.filter(\.isIntraday)) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden().frame(width: 70)
                    }
                    Button("Run") { Task { await run() } }.keyboardShortcut(.defaultAction)
                }
                Text("Answers in the EODHD API's shape, served only from what is stored on this Mac: no request is sent and no API call is spent.")
                    .font(.caption).foregroundStyle(.secondary)
                ScrollView {
                    Text(output.isEmpty ? "Pick a query and a symbol, then Run." : output)
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .foregroundStyle(output.isEmpty ? .secondary : .primary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 6))
            }
            .padding(12)
            .frame(minHeight: 220)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Stored").font(.headline)
                    Text("\(entries.count) series · \(ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file))")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Refresh") { Task { await loadInventory() } }
                    Button("Remove Selected", role: .destructive) { Task { await removePicked() } }.disabled(picked.isEmpty)
                    Button("Clear All…", role: .destructive) { confirmClear = true }.disabled(entries.isEmpty && total == 0)
                }
                Table(entries, selection: $picked) {
                    TableColumn("Symbol") { e in Text(e.symbol).bold() }.width(min: 90, ideal: 120)
                    TableColumn("Source") { e in Text(model.config(e.provider)?.name ?? "\(e.provider) (removed)") }.width(min: 70, ideal: 100)
                    TableColumn("Interval") { e in Text(e.interval.rawValue) }.width(50)
                    TableColumn("Bars") { e in Text(e.bars.formatted()).monospacedDigit() }.width(70)
                    TableColumn("From") { e in Text(e.first.map { date($0, e.interval) } ?? "—").monospacedDigit() }
                    TableColumn("To") { e in Text(e.last.map { date($0, e.interval) } ?? "—").monospacedDigit() }
                    TableColumn("Size") { e in Text(ByteCountFormatter.string(fromByteCount: Int64(e.bytes), countStyle: .file)).monospacedDigit() }.width(70)
                }
                .contextMenu(forSelectionType: BarCache.Entry.ID.self) { ids in
                    if let e = entries.first(where: { ids.contains($0.id) }) {
                        Button("Query \(e.symbol)") { use(e) }
                    }
                } primaryAction: { ids in
                    if let e = entries.first(where: { ids.contains($0.id) }) { use(e) }
                }
            }
            .padding(12)
            .frame(minHeight: 160)
        }
        .frame(minWidth: 760, minHeight: 520)
        .task { await loadInventory() }
        .confirmationDialog("Remove all stored prices?", isPresented: $confirmClear) {
            Button("Remove All", role: .destructive) { Task { await model.clearBarCache(); await loadInventory() } }
        } message: {
            Text("Charts load them again from the providers, which costs API calls.")
        }
    }

    func date(_ d: Date, _ i: BarInterval) -> String {
        i.isIntraday ? d.formatted(date: .numeric, time: .shortened) : d.formatted(date: .numeric, time: .omitted)
    }

    func use(_ e: BarCache.Entry) {
        symbol = e.symbol
        if e.interval.isIntraday { query = .intraday; interval = e.interval } else { query = .eod }
        if let f = e.first { from = max(f, (e.last ?? .now).addingTimeInterval(-30 * 86_400)) }
        if let l = e.last { to = l }
        Task { await run() }
    }

    func loadInventory() async {
        let ids = model.data.providers.map(\.id)
        entries = await model.cache.inventory(providers: ids)
        total = await model.cache.totalBytes()
    }

    func removePicked() async {
        for e in entries where picked.contains(e.id) {
            await model.cache.remove(provider: e.provider, symbol: e.symbol, interval: e.interval)
        }
        picked = []
        await loadInventory()
    }

    /// The provider a symbol is stored under: a followed symbol's own, else whatever has it.
    func providerFor(_ s: String) -> String {
        if let i = model.knownInstruments.first(where: { $0.symbol.caseInsensitiveCompare(s) == .orderedSame }) { return i.providerID }
        if let e = entries.first(where: { $0.symbol.caseInsensitiveCompare(s) == .orderedSame }) { return e.provider }
        return model.data.activeProviderID
    }

    func run() async {
        let s = symbol.trimmingCharacters(in: .whitespaces)
        let pid = providerFor(s)
        let stored = entries.first { $0.symbol.caseInsensitiveCompare(s) == .orderedSame && $0.provider == pid }?.symbol ?? s
        var bars: [BarInterval: [Bar]] = [:]
        if [.eod, .intraday, .coverage].contains(query) {
            for iv in BarInterval.allCases { bars[iv] = await model.cache.stored(provider: pid, symbol: stored, interval: iv) }
        }
        let splits = query == .splits ? await model.cache.storedSplits(provider: pid, symbol: stored) : nil
        var quotes: [String: Quote] = [:]
        for i in model.knownInstruments { if let q = model.quotes[i.id] { quotes[i.symbol] = q } }
        let frozen = bars
        let store = LocalStore(bars: { _, iv in frozen[iv] ?? [] }, quotes: quotes, instruments: model.knownInstruments,
                               splits: { _ in splits })
        let start = Calendar.current.startOfDay(for: from)
        let end = Calendar.current.startOfDay(for: to)
        output = LocalAPI.text(LocalAPI.run(query, s, from: start, to: end, interval: interval, store: store))
        if query == .splits && splits == nil { output += "\n\nNo splits stored for \(s): Portfolio → Check for Splits stores them." }
        if query == .div { output += "\n\nDividends are not stored." }
    }
}
