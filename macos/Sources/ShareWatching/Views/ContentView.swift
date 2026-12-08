// SPDX-License-Identifier: Apache-2.0
import ShareWatchingCore
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var reopened = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 240, ideal: 290)
        } detail: {
            switch model.selection {
            case .instrument(let id):
                if let inst = model.instrument(id) {
                    ChartScreen(instrument: inst).id(inst.id)
                } else {
                    ContentUnavailableView("Symbol not found", systemImage: "questionmark")
                }
            case .portfolio:
                PortfolioView()
            case .costs:
                CostView()
            case .taxes:
                TaxView()
            case .alerts:
                AlertsView()
            case .rebalance:
                if model.groupTargetsActive { GroupRebalanceView() } else { RebalanceView() }
            case .compare:
                CompareView()
            case .backtest:
                BacktestView()
            case .plan:
                PlanView()
            case .advisor:
                AdvisorView()
            case .triggers:
                TriggerEventsView()
            case .trade:
                TradeView()
            case .journal:
                JournalView()
            case nil:
                ContentUnavailableView("Pick a symbol", systemImage: "chart.xyaxis.line",
                                       description: Text("Or press ⌘K to add one."))
            }
        }
        .onAppear {
            // The chart windows that were open when the app quit (opening one that is already
            // open just brings it forward).
            guard !reopened else { return }
            reopened = true
            for t in model.data.chartWindows { openWindow(id: "chart", value: t) }
        }
        .sheet(isPresented: $model.showSearch) { SearchSheet() }
        .sheet(item: $model.editingAlert) { r in AlertEditor(rule: r) }
        .sheet(item: $model.costSheetFor) { inst in
            VStack(alignment: .trailing) {
                CostView(instrument: inst, compact: true)
                Button("Done") { model.costSheetFor = nil }.keyboardShortcut(.defaultAction)
            }
            .padding(20)
            .frame(width: 820, height: 620)
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { model.showSearch = true } label: { Label("Add Symbol", systemImage: "plus") }
                    .help("Add a symbol (⌘K)")
            }
            ToolbarItem(placement: .navigation) {
                SettingsLink { Label("Data Providers", systemImage: "antenna.radiowaves.left.and.right") }
                    .help("Data providers and API keys (⌘,)")
            }
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var renaming: UUID?

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section {
                Label("Portfolio", systemImage: "briefcase").tag(SidebarItem.portfolio)
                Label("Trade", systemImage: "arrow.left.arrow.right")
                    .badge(model.data.brokerOrders.filter(\.status.isOpen).count)
                    .tag(SidebarItem.trade)
                Label("Monthly plan", systemImage: "calendar.badge.clock")
                    .badge(model.planDue ? 1 : 0)
                    .tag(SidebarItem.plan)
                Label("Journal", systemImage: "book.closed")
                    .badge(model.data.journal.filter { $0.due() }.count)
                    .tag(SidebarItem.journal)
                Label("Advisor", systemImage: "sparkles").tag(SidebarItem.advisor)
                Label("Capital gains tax", systemImage: "building.columns").tag(SidebarItem.taxes)
                Label("Order costs", systemImage: "eurosign.circle").tag(SidebarItem.costs)
                Label {
                    Text("Alerts")
                } icon: {
                    Image(systemName: model.data.alerts.contains(where: \.enabled) ? "bell.fill" : "bell")
                }
                .badge(model.data.alertEvents.filter { Date.now.timeIntervalSince($0.date) < 86_400 }.count)
                .tag(SidebarItem.alerts)
                Label("Trigger events", systemImage: "bolt.horizontal")
                    .badge(model.data.triggerEvents.filter { Date.now.timeIntervalSince($0.date) < 86_400 }.count)
                    .tag(SidebarItem.triggers)
                Label("Rebalance", systemImage: "scalemass").tag(SidebarItem.rebalance)
                Label("Compare", systemImage: "chart.line.uptrend.xyaxis").tag(SidebarItem.compare)
                Label("Backtest", systemImage: "clock.arrow.circlepath").tag(SidebarItem.backtest)
            }
            ForEach(model.data.watchlists) { list in
                let listB = $model.data.watchlists.element(list.id, fallback: list)
                Section {
                    ForEach(list.items) { item in
                        WatchRow(instrument: item.instrument)
                            .tag(SidebarItem.instrument(item.id))
                            .contextMenu {
                                Button("Open in New Window") { openWindow(id: "chart", value: item.id) }
                                Divider()
                                Button("Buy…") { model.tradeIntent = TradeIntent(instrument: item.instrument, side: .buy); model.selection = .trade }
                                Button("Sell…") { model.tradeIntent = TradeIntent(instrument: item.instrument, side: .sell); model.selection = .trade }
                                Button("Order costs…") { model.costSheetFor = item.instrument }
                                Button("Add alert…") { model.editingAlert = AlertRule(instrument: item.instrument,
                                    condition: .priceBelow(((model.quotes[item.id]?.price ?? 0) * 0.95).cents)) }
                                Divider()
                                Button("Remove from \(list.name)", role: .destructive) { model.remove(item.id, from: list.id) }
                            }
                    }
                    .onMove { listB.wrappedValue.items.move(fromOffsets: $0, toOffset: $1) }
                } header: {
                    HStack {
                        if renaming == list.id {
                            TextField("Name", text: listB.name).onSubmit {
                                // A watchlist keeps a name: an emptied one gets a plain one back.
                                if listB.wrappedValue.name.trimmingCharacters(in: .whitespaces).isEmpty { listB.wrappedValue.name = "Watchlist" }
                                renaming = nil
                            }
                        } else {
                            Text(list.name)
                        }
                        Spacer()
                        Menu {
                            Button("Rename") { renaming = list.id }
                            Button("New watchlist") { model.data.watchlists.append(Watchlist(name: "Watchlist \(model.data.watchlists.count + 1)")) }
                            if model.data.watchlists.count > 1 {
                                Button("Delete watchlist", role: .destructive) { model.deleteWatchlist(list.id) }
                            }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize()
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { StatusBar() }
    }
}

struct WatchRow: View {
    @Environment(AppModel.self) private var model
    let instrument: Instrument

    var body: some View {
        let q = model.quotes[instrument.id]
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(instrument.symbol).font(.body.weight(.semibold))
                Text(instrument.name).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text(q.map { Fmt.price($0.price) } ?? "—").monospacedDigit()
                HStack(spacing: 4) {
                    if let q, let f = model.fxFactor(instrument.currency), f != 1 {
                        Text("≈ \(model.baseSign) \(Fmt.price(q.price * f))").foregroundStyle(.secondary)
                    }
                    Text(q?.changePercent.map { Fmt.percent($0) } ?? "")
                        .foregroundStyle(Fmt.color(q?.changePercent))
                }
                .font(.caption).monospacedDigit()
            }
        }
        .padding(.vertical, 2)
    }
}

struct StatusBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(model.quoteErrors.sorted(by: { $0.key < $1.key }), id: \.key) { pid, err in
                Label(pid == "fx" ? err : "\(model.config(pid)?.name ?? pid): \(err)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).lineLimit(2)
            }
            TradingBadge()
            PlanBadges()
            if let t = model.lastRefresh {
                Text("Quotes updated \(t.formatted(date: .omitted, time: .standard))").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .overlay(alignment: .bottomTrailing) {
            SettingsLink { Label("Data Providers…", systemImage: "antenna.radiowaves.left.and.right") }
                .buttonStyle(.borderless).font(.caption).padding(8)
                .help("Choose a data provider and enter its API key")
        }
    }
}

enum Fmt {
    static func price(_ v: Double) -> String {
        let a = abs(v)
        let d = a >= 1000 ? 2 : a >= 1 ? 2 : a >= 0.01 ? 4 : 6
        return v.formatted(.number.precision(.fractionLength(d)))
    }

    static func percent(_ v: Double) -> String { (v >= 0 ? "+" : "") + v.formatted(.number.precision(.fractionLength(2))) + "%" }

    static func money(_ v: Double) -> String { v.formatted(.number.precision(.fractionLength(2))) }

    static func color(_ v: Double?) -> Color {
        guard let v else { return .secondary }
        return v > 0 ? .green : v < 0 ? .red : .secondary
    }
}

/// What the EODHD plan allows: real-time stream and intraday prices (hover for details).
struct PlanBadges: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let shown = model.eodhdInUse.compactMap { p in model.data.planFeatures[p.id].map { (p.id, $0) } }
        ForEach(shown, id: \.0) { pid, f in
            HStack(spacing: 10) {
                badge("Real-time", f.realtime, yes: "bolt.fill", no: "clock")
                badge("Intraday", f.intraday, yes: "chart.bar.fill", no: "lock.fill")
                if let b = model.apiBudgets[pid], b.known { BudgetBadge(budget: b) }
            }
            .help(details(pid, f))
        }
    }

    func badge(_ title: String, _ a: Availability, yes: String, no: String) -> some View {
        Label(title, systemImage: a == .yes ? yes : a == .no ? no : "questionmark.circle")
            .foregroundStyle(a == .yes ? Color.green : a == .no ? Color.secondary : Color.orange)
            .strikethrough(a == .no)
    }

    func details(_ pid: String, _ f: PlanFeatures) -> String {
        var lines = ["\(model.config(pid)?.name ?? "EODHD")" + (f.subscription.map { " · plan: \($0)" } ?? "")]
        switch f.realtime {
        case .yes:
            let n = model.knownInstruments.filter { $0.providerID == pid && model.isStreamed($0) }.count
            lines.append("Real-time: yes. \(n) symbol\(n == 1 ? "" : "s") streamed live (US, crypto, forex); others are polled, delayed.")
        case .no: lines.append("Real-time: no. Quotes are delayed (15–20 min) and polled. " + f.realtimeNote)
        case .unknown: lines.append("Real-time: not known yet, so quotes are polled (delayed). " + f.realtimeNote)
        }
        switch f.intraday {
        case .yes: lines.append("Intraday: yes. " + f.intradayNote)
        case .no: lines.append("Intraday: no. Intraday intervals and per-day indicators are locked; charts show daily bars. " + f.intradayNote)
        case .unknown: lines.append("Intraday: not known yet; learnt from the first intraday request.")
        }
        if let c = f.checked { lines.append("Stream tested \(c.formatted(date: .abbreviated, time: .shortened)).") }
        if let b = model.apiBudgets[pid], b.known { lines.append(BudgetBadge.details(b, pacing: model.pacing[pid])) }
        return lines.joined(separator: "\n")
    }
}

/// Calls left today from the EODHD plan's daily allowance.
struct BudgetBadge: View {
    var budget: APIBudget

    var body: some View {
        let low = budget.remaining <= budget.reserve
        Label("\(budget.remaining.formatted()) calls", systemImage: budget.exhausted ? "xmark.octagon" : "gauge.with.dots.needle.33percent")
            .foregroundStyle(budget.exhausted ? Color.red : low ? Color.orange : Color.secondary)
    }

    static func details(_ b: APIBudget, pacing: String? = nil) -> String {
        var s = "API calls today: \(b.used.formatted()) of \(b.limit.formatted()) used, \(b.remaining.formatted()) left (resets at midnight GMT)."
        s += " \(b.reserve.formatted()) are kept for what you open: price refreshes and background checks stop before that."
        if let pacing { s += " " + pacing }
        if b.heldBack > 0 { s += " \(b.heldBack) background request\(b.heldBack == 1 ? "" : "s") held back so far." }
        if b.exhausted { s += " The allowance is used up: only what you open is still tried." }
        if !b.spent.isEmpty {
            s += "\nSpent by this app today: " + b.spent.sorted { $0.value > $1.value }.map { "\($0.value) on \($0.key)" }.joined(separator: ", ") + "."
            let other = b.used - b.spent.values.reduce(0, +)
            if other > 0 { s += " The other \(other) were used before the app kept count today, or elsewhere with the same key." }
        } else if b.used > 0 {
            s += "\nThis app hasn't spent any of today's \(b.used.formatted()) calls since it started counting: they were used earlier, or elsewhere with the same key (e.g. another app or the website)."
        }
        return s
    }
}
