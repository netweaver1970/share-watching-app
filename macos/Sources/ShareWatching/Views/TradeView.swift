// SPDX-License-Identifier: Apache-2.0
// The order ticket and the orders placed: the same screen for every broker. A broker with an
// API takes the order; for a ticket broker you place it at the broker and record the execution;
// the practice broker fills against the app's quotes. Practice and real money are marked apart.
import AppKit
import ShareWatchingCore
import SwiftUI

struct TradeView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = SettingsView.Tab.providers.rawValue
    @State private var brokerID: String?
    @State private var instrument: Instrument?
    @State private var side: OrderSide = .buy
    @State private var quantity: Double = 0
    @State private var type: OrderType = .market
    @State private var limit: Double = 0
    @State private var duration: OrderDuration = .day
    @State private var isin = ""
    /// The ISIN the app filled in, and where it came from (shown while the field still holds it).
    @State private var isinFound: (isin: String, note: String)?
    @State private var findingISIN = false
    @State private var accounts: [BrokerAccount] = []
    @State private var accountID: String?
    @State private var matches: [BrokerInstrument] = []
    @State private var matchRef: String?
    @State private var lookupError: String?
    @State private var looking = false
    @State private var check: OrderCheck?
    @State private var checking = false
    @State private var confirming = false
    @State private var placing = false
    @State private var error: String?
    @State private var selectedOrder: UUID?
    @State private var entryBars: (id: String, bars: [Bar])?
    /// The journal entry written with the order.
    @State private var why = ""
    @State private var changeMind = ""
    @State private var reviewMonths: Int? = 3

    var config: BrokerConfiguration? { brokerID.flatMap(model.brokerConfig) }
    var broker: (any Broker)? { brokerID.flatMap { try? model.broker($0) } }
    var caps: BrokerCapabilities? { broker?.capabilities }
    var price: Double? { instrument.flatMap { model.quotes[$0.id]?.price } }
    var match: BrokerInstrument? { matches.first { $0.ref == matchRef } ?? matches.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Trade").font(.title2.bold())
                if model.data.brokers.isEmpty {
                    noBroker
                } else {
                    ticket
                }
                OrdersList(selection: $selectedOrder)
                if let id = selectedOrder, let o = model.data.brokerOrders.first(where: { $0.id == id && !$0.hidden }) {
                    OrderDetail(order: o).id(o.id)
                }
                Text("Orders are yours: check them before you confirm. Estimates use the tariff in Settings → Costs & Taxes. Not financial advice.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .frame(maxWidth: 980, alignment: .leading)
        }
        .navigationTitle("Trade")
        .onAppear(perform: start)
        .onChange(of: model.tradeIntent) { start() }
        .task(id: brokerID) { await loadAccounts() }
        .task(id: "\(brokerID ?? "")|\(instrument?.id ?? "")|\(isin)") { await lookUp() }
        .task(id: "\(brokerID ?? "")|\(instrument?.id ?? "")") { await fillISIN() }
        // A year of daily prices for the entry check: shared with the alerts, kept 15 minutes.
        .task(id: instrument?.id) {
            guard let i = instrument else { return }
            let h = await model.history(for: i, priority: .interactive)
            if instrument?.id == i.id { entryBars = (i.id, h?.bars ?? []) }
        }
        .onChange(of: instrument) {
            isin = instrument.flatMap { model.data.costInfo(for: $0).isin } ?? ""
            check = nil
        }
        .onChange(of: type) {
            if type == .limit, limit == 0, let p = price { limit = (p * 100).rounded() / 100 }
            if type == .market { duration = .day }
        }
        .onChange(of: brokerID) {
            if let c = caps, !c.durations.contains(duration) { duration = c.durations.first ?? .day }
            if let b = brokerID { model.data.activeBrokerID = b }
            check = nil
        }
        // "Use first" in Settings moves the ticket to that broker too.
        .onChange(of: model.data.activeBrokerID) {
            if let a = model.data.activeBrokerID, a != brokerID, model.brokerConfig(a) != nil { brokerID = a }
        }
        // A check or a refusal is about the order as it was: any change makes it stale.
        .onChange(of: "\(side)|\(quantity)|\(type)|\(limit)|\(duration)|\(isin)|\(accountID ?? "")|\(matchRef ?? "")") {
            check = nil
            error = nil
        }
        .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button(caps?.placesOrders == false ? "Create Ticket" : (caps?.practice == true ? "Place Practice Order" : "Place Order")) { Task { await place() } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(confirmMessage) }
    }

    var noBroker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No broker set up yet.").font(.headline)
            Text("Start with the practice broker to try the whole flow with practice money, or add one of your banks and brokers: an order ticket you place on its website, or its API where the app can connect to one (try its test environment first).")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Add Practice Broker") { brokerID = model.addBroker(kind: BrokerRegistry.practice) }
                    .buttonStyle(.borderedProminent)
                Menu("Add Bank or Broker") { ConnectionChoices { brokerID = $0 } }.fixedSize()
                Button("Brokers…") { openBrokerSettings() }
            }
        }
    }

    // MARK: ticket

    var ticket: some View {
        @Bindable var model = model
        return GroupBox {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 9) {
                GridRow {
                    Text("Broker")
                    HStack {
                        Picker("", selection: $brokerID) {
                            ForEach(model.data.brokers) { Text($0.name).tag(Optional($0.id)) }
                        }
                        .labelsHidden().frame(maxWidth: 260)
                        if let c = caps { MoneyBadge(caps: c, name: config?.name ?? "") }
                        Spacer()
                        Button("Brokers…") { openBrokerSettings() }.controlSize(.small)
                    }
                }
                if !accounts.isEmpty {
                    GridRow {
                        Text("Account")
                        Picker("", selection: $accountID) {
                            ForEach(accounts) { a in
                                Text(a.name + " · " + a.currency + (a.cash.map { "  (cash \(Fmt.money($0)))" } ?? "")).tag(Optional(a.id))
                            }
                        }
                        .labelsHidden().frame(maxWidth: 420)
                    }
                }
                if let c = config, c.kind == BrokerRegistry.practice, let cash = model.practiceCash(c) {
                    GridRow {
                        Text("Practice cash")
                        Text("\(Fmt.money(cash)) \(c.values["currency"]?.isEmpty == false ? c.values["currency"]!.uppercased() : "EUR")").monospacedDigit()
                    }
                }
                GridRow {
                    Text("Instrument")
                    Picker("", selection: $instrument) {
                        Text("Choose…").tag(Instrument?.none)
                        ForEach(model.knownInstruments) { i in Text("\(i.symbol)  \(i.name)").tag(Optional(i)) }
                    }
                    .labelsHidden().frame(maxWidth: 420)
                }
                GridRow {
                    Text("ISIN")
                    HStack {
                        TextField("", text: $isin, prompt: Text(caps?.needsISIN == true ? "Needed by \(config?.name ?? "the broker")" : "Optional"))
                            .frame(width: 160).font(.body.monospaced())
                            .onSubmit(saveISIN)
                        if let i = instrument, model.data.costInfo(for: i).isin != nil, isin != model.data.costInfo(for: i).isin {
                            Button("Save") { saveISIN() }.controlSize(.small)
                        }
                        if findingISIN {
                            ProgressView().controlSize(.small)
                            Text("Looking up the ISIN…").font(.caption).foregroundStyle(.secondary)
                        } else if let f = isinFound, f.isin == isin {
                            Text(f.note).font(.caption).foregroundStyle(.secondary)
                        } else if isin.isEmpty, instrument != nil, caps?.needsISIN == true {
                            Text("Not found by your data provider: enter it (the fund's or broker's page shows it).")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                // Shown when the broker knows the instrument under its own name or listings, or can't find it.
                if looking || lookupError != nil || matches.count > 1 || matches.first.map({ $0.symbol != instrument?.symbol }) == true {
                    GridRow {
                        Text("At the broker")
                        HStack {
                            if looking { ProgressView().controlSize(.small) }
                            if matches.isEmpty {
                                Text(lookupError ?? (looking ? "Looking it up…" : "No match yet")).foregroundStyle(lookupError == nil ? Color.secondary : Color.orange)
                                    .fixedSize(horizontal: false, vertical: true)
                            } else {
                                Picker("", selection: $matchRef) {
                                    ForEach(matches) { m in
                                        Text([m.symbol, m.name, m.exchange, m.currency].filter { !$0.isEmpty }.joined(separator: " · ")).tag(Optional(m.ref))
                                    }
                                }
                                .labelsHidden().frame(maxWidth: 520)
                            }
                        }
                    }
                }
                GridRow {
                    Text("Order")
                    HStack(spacing: 12) {
                        Picker("", selection: $side) { ForEach(OrderSide.allCases) { Text($0.rawValue).tag($0) } }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 140)
                        TextField("", value: $quantity, format: .number).frame(width: 90).multilineTextAlignment(.trailing)
                        Text("units").foregroundStyle(.secondary)
                        if side == .sell, let c = config, let i = instrument {
                            let can = model.sellable(i, broker: c, practice: caps?.practice ?? false)
                            Button("All (\(can.formatted()))") { quantity = can }.controlSize(.small).disabled(can <= 0)
                        }
                    }
                }
                GridRow {
                    Text("Type")
                    HStack(spacing: 12) {
                        Picker("", selection: $type) { ForEach(caps?.orderTypes ?? OrderType.allCases) { Text($0.label).tag($0) } }
                            .pickerStyle(.segmented).labelsHidden().frame(width: 160)
                        if type == .limit {
                            TextField("", value: $limit, format: .number).frame(width: 100).multilineTextAlignment(.trailing)
                            Text(instrument?.currency ?? "").foregroundStyle(.secondary)
                        }
                        Picker("", selection: $duration) { ForEach(caps?.durations ?? OrderDuration.allCases) { Text($0.label).tag($0) } }
                            .labelsHidden().fixedSize()
                            .disabled(type == .market).help(type == .market ? "A market order is a day order." : "")
                    }
                }
                if let i = instrument, let c = config {
                    GridRow(alignment: .top) {
                        Text("Estimate")
                        estimate(i, c)
                    }
                    GridRow(alignment: .top) {
                        Text("Entry check")
                        entryCheck(i, c)
                    }
                    GridRow(alignment: .top) {
                        Text("Journal")
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("", text: $why, prompt: Text("Why: the reason, in your own words (optional)"), axis: .vertical)
                                .lineLimit(1...4).frame(maxWidth: 520)
                            TextField("", text: $changeMind, prompt: Text("What would make you change your mind"), axis: .vertical)
                                .lineLimit(1...3).frame(maxWidth: 520)
                            Picker("Look back in", selection: $reviewMonths) {
                                Text("Don't ask").tag(Int?.none)
                                ForEach(JournalEntry.reviewMonths, id: \.self) { Text("\($0) month\($0 == 1 ? "" : "s")").tag(Int?.some($0)) }
                            }
                            .fixedSize()
                            Text("Kept in the Journal with the order and the price, so you can look back later.")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(6)
            if let check {
                VStack(alignment: .leading, spacing: 3) {
                    Label(check.ok ? "The broker's check passed" : "The broker's check found a problem",
                          systemImage: check.ok ? "checkmark.circle" : "exclamationmark.octagon")
                        .foregroundStyle(check.ok ? .green : .red)
                    ForEach(check.messages, id: \.self) { Text($0).font(.callout).fixedSize(horizontal: false, vertical: true) }
                    if let f = check.fees { Text("Fees by the broker: \(Fmt.money(f))\(accountCurrency.map { " " + $0 } ?? "")").font(.callout) }
                    if let e = check.estimatedCash { Text("Cash needed by the broker: \(Fmt.money(e))\(accountCurrency.map { " " + $0 } ?? "")").font(.callout) }
                }
                .padding(.horizontal, 6)
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.horizontal, 6)
            }
            HStack {
                Spacer()
                if checking || placing { ProgressView().controlSize(.small) }
                Button("Check") { Task { await runCheck() } }
                    .disabled(request == nil || checking || placing)
                Button(caps?.placesOrders == false ? "Prepare Ticket…" : "Review Order…") { reviewOrder() }
                    .buttonStyle(.borderedProminent)
                    .tint(caps?.practice == false && caps?.placesOrders == true ? .red : .accentColor)
                    .disabled(request == nil || placing || model.placingOrder)
            }
            .padding(6)
        } label: { Label("New order", systemImage: "arrow.left.arrow.right") }
    }

    /// Hours, spread, fees and where the price stands; refreshed every minute for the hours.
    func entryCheck(_ i: Instrument, _ c: BrokerConfiguration) -> some View {
        TimelineView(.periodic(from: .now, by: 60)) { ctx in
            let bars = entryBars?.id == i.id ? entryBars!.bars : []
            let p = type == .limit && limit > 0 ? limit : price
            let check = model.entryCheck(i, side: side, quantity: quantity, price: p, broker: c, bars: bars, now: ctx.date)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(check.lines, id: \.self) { l in
                    Label {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(l.title)
                            Text(l.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: l.tone == .good ? "checkmark.circle" : l.tone == .caution ? "exclamationmark.triangle" : "info.circle")
                            .foregroundStyle(l.tone == .good ? Color.green : l.tone == .caution ? .orange : .secondary)
                    }
                }
                // The spread against what is usual, and a cheaper listing elsewhere (Trading tab).
                ForEach(model.quality.warnings(i, amount: p.map { quantity * $0 }.flatMap { $0 > 0 ? $0 : nil }), id: \.self) { w in
                    Label {
                        Text(w).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                    }
                }
                if entryBars?.id != i.id { Text("Loading the price history…").font(.caption).foregroundStyle(.secondary) }
                Text("When and at what price you would trade, not whether the fund is good value. Holidays are not known. Not financial advice.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 620, alignment: .leading)
        }
        // Saxo has no daily allowance: the listings are compared once per instrument per session.
        .task(id: i.id) {
            if model.quality.checks[i.id] == nil, model.quality.canCheckListings() { await model.quality.checkListings(i) }
        }
    }

    @ViewBuilder func estimate(_ i: Instrument, _ c: BrokerConfiguration) -> some View {
        let p = type == .limit && limit > 0 ? limit : price
        VStack(alignment: .leading, spacing: 2) {
            if let p, quantity > 0 {
                let cost = model.estimate(i, side: side, quantity: quantity, price: p, broker: c)
                Text("About \(Fmt.money(quantity * p)) \(i.currency) at \(Fmt.price(p))" + (type == .market ? " (latest price)" : " (limit)"))
                Text("Fees about € \(Fmt.money(cost.total - cost.spread))"
                     + " (commission \(cost.commission.map { "€ " + Fmt.money($0) } ?? "unknown"), stock exchange tax € \(Fmt.money(cost.tob))"
                     + (cost.fx.map { $0 > 0 ? ", currency € \(Fmt.money($0))" : "" } ?? ", currency unknown") + ")"
                     + " · \(model.tariff(for: c).name) tariff")
                    .foregroundStyle(.secondary)
                ForEach(cost.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            } else if p == nil {
                Text("No price yet for \(i.symbol): refresh the quotes (⌘R).").foregroundStyle(.secondary)
            } else {
                Text("Enter a quantity.").foregroundStyle(.secondary)
            }
        }
        .monospacedDigit()
    }

    // MARK: actions

    var request: OrderRequest? {
        guard let i = instrument, quantity > 0, let m = match else { return nil }
        var fees: Double?
        if let c = config, let p = type == .limit && limit > 0 ? limit : price {
            let cost = model.estimate(i, side: side, quantity: quantity, price: p, broker: c)
            fees = cost.total - cost.spread
        }
        let trimmed = isin.filter { !$0.isWhitespace }.uppercased()
        return OrderRequest(instrument: i, brokerInstrument: m, side: side, quantity: quantity, type: type,
                            limitPrice: type == .limit ? limit : nil, duration: duration, accountID: accountID,
                            isin: trimmed.isEmpty ? nil : trimmed, estimatedFees: fees)
    }

    var confirmTitle: String {
        guard let r = request, let c = config else { return "" }
        if caps?.placesOrders == false { return "Prepare a ticket for \(c.name): \(r.summary)?" }
        return (caps?.practice == true ? "Practice order: " : "REAL order at \(c.name): ") + r.summary + "?"
    }

    var confirmMessage: String {
        guard let r = request, let i = instrument, let c = config else { return "" }
        var lines: [String] = []
        if let p = r.limitPrice ?? price { lines.append("About \(Fmt.money(r.quantity * p)) \(i.currency), fees about € \(Fmt.money(r.estimatedFees ?? 0)).") }
        lines.append("Valid: \(r.duration.label).")
        let m = r.brokerInstrument
        if !(m.exchange.isEmpty && m.currency.isEmpty) {
            lines.append("At \(c.name): " + [m.symbol, m.exchange, m.currency].filter { !$0.isEmpty }.joined(separator: " · ") + ".")
        }
        if r.currencyDiffers {
            lines.append("This listing trades in \(m.currency), not in \(i.currency) like your \(i.symbol): amounts and fees differ from the estimate.")
        }
        if caps?.placesOrders == false {
            lines.append("Nothing is sent: you place the order at \(c.name) yourself and record the execution here.")
        } else if caps?.practice == true {
            lines.append("Practice money: nothing real is bought or sold.")
        } else {
            lines.append("This sends a real order to \(c.name) with your money. It may execute at once.")
        }
        if c.addToPortfolio { lines.append("Executions are added to your Portfolio.") }
        return lines.joined(separator: "\n")
    }

    var accountCurrency: String? {
        let a = accounts.first { $0.id == accountID } ?? accounts.first
        return a.flatMap { $0.currency.isEmpty ? nil : $0.currency }
    }

    func openBrokerSettings() {
        settingsTab = SettingsView.Tab.brokers.rawValue
        openSettings()
    }

    func start() {
        if brokerID == nil || model.brokerConfig(brokerID!) == nil { brokerID = model.activeBroker?.id }
        if let t = model.tradeIntent {
            instrument = t.instrument
            side = t.side
            model.tradeIntent = nil
        } else if instrument == nil, case .instrument(let id) = model.selection { instrument = model.instrument(id) }
        if let i = instrument, isin.isEmpty { isin = model.data.costInfo(for: i).isin ?? "" }
    }

    /// Fills in the instrument's ISIN when the field is empty: from its name or the data provider.
    func fillISIN() async {
        isinFound = nil
        // Only for a broker that finds instruments by ISIN: others search by symbol, and the
        // lookup costs a provider request.
        guard let i = instrument, isin.isEmpty, caps?.needsISIN == true else { return }
        findingISIN = true
        defer { findingISIN = false }
        let r = await model.findISIN(i)
        guard !Task.isCancelled, instrument?.id == i.id, isin.isEmpty, let r else { return }
        isin = r.isin
        switch r.source {
        case .saved: isinFound = nil
        case .name: isinFound = (r.isin, "From the instrument's name.")
        case .provider(let name): isinFound = (r.isin, "Found by \(name): check it on the broker's order screen.")
        }
    }

    func saveISIN() {
        guard let i = instrument else { return }
        let v = isin.filter { !$0.isWhitespace }.uppercased()
        model.data.costInfo[i.id, default: InstrumentCostInfo()].isin = v.isEmpty ? nil : v
    }

    func loadAccounts() async {
        accounts = []
        guard let b = broker else { return }
        accounts = (try? await b.accounts()) ?? []
        if accountID == nil || !accounts.contains(where: { $0.id == accountID }) { accountID = accounts.first?.id }
    }

    func lookUp() async {
        matches = []
        lookupError = nil
        guard let b = broker, let i = instrument else { return }
        try? await Task.sleep(for: .milliseconds(400))   // typing an ISIN
        guard !Task.isCancelled else { return }
        looking = true
        defer { looking = false }
        do {
            let t = isin.trimmingCharacters(in: .whitespaces)
            matches = try await b.find(i, isin: t.isEmpty ? nil : t.uppercased())
            matchRef = matches.first?.ref
            if matches.isEmpty { lookupError = "\(config?.name ?? "The broker") has no match: enter the ISIN." }
        } catch is CancellationError {
        } catch {
            lookupError = error.localizedDescription
        }
    }

    func runCheck() async {
        guard let r = request, let b = broker, let c = config else { return }
        error = nil
        checking = true
        defer { checking = false }
        do {
            try model.validate(r, broker: c, capabilities: b.capabilities)
            check = try await b.check(r)
        } catch {
            check = nil
            self.error = error.localizedDescription
        }
    }

    func reviewOrder() {
        guard let r = request, let b = broker, let c = config else { return }
        error = nil
        do {
            try model.validate(r, broker: c, capabilities: b.capabilities)
            confirming = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    func place() async {
        guard let r = request, let c = config else { return }
        placing = true
        defer { placing = false }
        let before = Set(model.data.brokerOrders.map(\.id))
        do {
            saveISIN()
            let o = try await model.place(r, via: c)
            selectedOrder = o.id
            let reason = why.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reason.isEmpty {
                model.data.journal.insert(JournalEntry(kind: r.side == .buy ? .buy : .sell, instrument: r.instrument,
                                                       price: r.limitPrice ?? price, why: reason,
                                                       changeMind: changeMind.trimmingCharacters(in: .whitespacesAndNewlines),
                                                       reviewDate: JournalEntry.reviewDate(months: reviewMonths), orderID: o.id), at: 0)
                why = ""
                changeMind = ""
            }
            check = nil
            quantity = 0
        } catch {
            // An order kept although its answer went wrong: show it, and don't invite sending it again.
            if let kept = model.data.brokerOrders.first(where: { !before.contains($0.id) }) {
                selectedOrder = kept.id
                if kept.status == .unknown { quantity = 0 }
            }
            // After the fields change: a change clears the message, and this one must stay.
            let message = error.localizedDescription
            Task { @MainActor in self.error = message }
        }
    }
}

/// Practice money, a ticket you place yourself, or real money.
struct MoneyBadge: View {
    var caps: BrokerCapabilities
    var name: String
    var body: some View {
        let (text, color): (String, Color) = !caps.placesOrders ? ("YOU PLACE IT", .blue) : caps.practice ? ("PRACTICE MONEY", .orange) : ("REAL MONEY", .red)
        Text(text).font(.caption.bold()).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color, in: Capsule())
            .help(!caps.placesOrders ? "The app prepares the order; you place it at \(name) yourself."
                  : caps.practice ? "Orders use practice money: nothing real is bought or sold." : "Orders go to \(name) with your money.")
    }
}

struct OrdersList: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Orders").font(.headline)
                Spacer()
                if model.orderTask != nil { ProgressView().controlSize(.small).help("Following open orders") }
                Button("Refresh") { Task { await model.refreshOrders(force: true) } }.controlSize(.small)
                    .disabled(!model.data.brokerOrders.contains { $0.status.isOpen })
            }
            let shown = model.data.brokerOrders.filter { !$0.hidden }
            if shown.isEmpty {
                Text("No orders yet.").foregroundStyle(.secondary)
            } else {
                List(selection: $selection) {
                    ForEach(shown) { o in
                        HStack(spacing: 8) {
                            Text(o.created.formatted(date: .abbreviated, time: .shortened)).foregroundStyle(.secondary).frame(width: 140, alignment: .leading)
                            Text(o.brokerName).lineLimit(1).frame(width: 110, alignment: .leading)
                            if o.practice { Text("practice").font(.caption).foregroundStyle(.orange) }
                            Text(o.request.summary).lineLimit(1)
                            Spacer()
                            if let p = o.averagePrice { Text("\(o.filledQuantity.formatted()) @ \(Fmt.price(p))").monospacedDigit().foregroundStyle(.secondary) }
                            Text(o.status.label).foregroundStyle(color(o.status)).frame(width: 90, alignment: .trailing)
                        }
                        .tag(o.id)
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(minHeight: 120, idealHeight: 200, maxHeight: 260)
            }
        }
    }

    func color(_ s: OrderStatus) -> Color {
        switch s {
        case .filled: .green
        case .working, .partiallyFilled, .ticket: .blue
        case .rejected, .unknown: .red
        case .cancelled, .expired: .secondary
        }
    }
}

struct OrderDetail: View {
    @Environment(AppModel.self) private var model
    var order: BrokerOrder
    @State private var fillQty: Double = 0
    @State private var fillPrice: Double = 0
    @State private var fillFees: Double = 0
    @State private var fillDate = Date.now
    @State private var busy = false
    @State private var error: String?
    @State private var confirmCancel = false

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(order.request.summary).font(.headline)
                    Spacer()
                    Text(order.status.label).bold()
                }
                Text("\(order.brokerName)\(order.practice ? " · practice money" : "")\(order.brokerOrderID.map { " · order \($0)" } ?? "") · \(order.request.duration.label)")
                    .foregroundStyle(.secondary)
                if let m = order.message { Text(m).font(.callout).fixedSize(horizontal: false, vertical: true) }
                ForEach(Array(order.fills.enumerated()), id: \.offset) { _, f in
                    Text("Executed \(f.quantity.formatted()) at \(Fmt.price(f.price)) \(order.request.instrument.currency), fees € \(Fmt.money(f.fees)) · \(f.date.formatted(date: .abbreviated, time: .shortened))")
                        .monospacedDigit()
                }
                if !order.tradeIDs.isEmpty { Text("Booked in the Portfolio (\(order.tradeIDs.count) trade\(order.tradeIDs.count == 1 ? "" : "s")).").foregroundStyle(.secondary) }
                // A ticket (or one partly recorded) is completed by hand; a removed broker's too.
                if order.status == .ticket || order.status == .unknown
                    || (order.status == .partiallyFilled && (try? model.broker(order.brokerID))?.capabilities.placesOrders != true) {
                    ticket
                }
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
                HStack {
                    if order.status.isOpen {
                        Button(order.status == .ticket ? "Not Placed" : "Cancel Order", role: .destructive) { confirmCancel = true }
                            .disabled(busy)
                    } else {
                        Button("Remove from List") { model.removeOrder(order.id) }
                            .help("The trades it booked stay in the Portfolio.")
                    }
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                }
            }
            .padding(6)
        }
        .confirmationDialog(order.status == .ticket ? "Mark the ticket as not placed?" : "Cancel \(order.request.summary)?",
                            isPresented: $confirmCancel) {
            Button(order.status == .ticket ? "Mark Not Placed" : "Cancel Order", role: .destructive) {
                Task {
                    busy = true
                    defer { busy = false }
                    do { try await model.cancelOrder(order.id) } catch { self.error = error.localizedDescription }
                }
            }
            Button("Keep", role: .cancel) {}
        } message: {
            Text(order.status == .ticket ? "Only the ticket here is closed: if you did place it at \(order.brokerName), cancel it there."
                 : "\(order.brokerName) is asked to cancel it. Units that executed before stay executed.")
        }
        .onAppear {
            fillQty = max(0, order.request.quantity - order.filledQuantity)
            // Suggestions to overwrite with the broker's note: rounded like a note would show them.
            let p = order.request.limitPrice ?? model.quotes[order.request.instrument.id]?.price ?? 0
            let digits = p >= 1 ? 100.0 : 10_000.0
            fillPrice = (p * digits).rounded() / digits
            fillFees = ((order.request.estimatedFees ?? 0) * (order.request.quantity > 0 ? fillQty / order.request.quantity : 1) * 100).rounded() / 100
        }
    }

    @ViewBuilder var ticket: some View {
        if let b = try? model.broker(order.brokerID), let t = b.ticket(order.request) {
            Divider()
            Text("Place it at \(order.brokerName)").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                ForEach(t.lines, id: \.self) { l in
                    GridRow {
                        Text(l.label).foregroundStyle(.secondary)
                        Text(l.value).textSelection(.enabled).monospacedDigit()
                    }
                }
            }
            ForEach(t.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button("Copy Details") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(t.text, forType: .string)
                }
                if let u = t.url { Button("Open \(order.brokerName)") { NSWorkspace.shared.open(u) } }
            }
        }
        Divider()
        Text("When it has executed, enter what the broker's note says").font(.headline)
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
            GridRow {
                Text("Units")
                TextField("", value: $fillQty, format: .number).frame(width: 100)
                Text("Price (\(order.request.instrument.currency))")
                TextField("", value: $fillPrice, format: .number).frame(width: 100)
            }
            GridRow {
                Text("Fees (€)")
                TextField("", value: $fillFees, format: .number).frame(width: 100)
                Text("When")
                DatePicker("", selection: $fillDate).labelsHidden()
            }
        }
        Button("Record Execution") {
            let left = order.request.quantity - order.filledQuantity
            guard fillQty > 0, fillQty <= left + 1e-9, fillPrice > 0, fillFees >= 0 else {
                error = "Enter up to \(left.formatted()) units, a price above 0 and fees of 0 or more."
                return
            }
            error = nil
            model.recordFill(OrderFill(date: fillDate, quantity: fillQty, price: fillPrice, fees: fillFees), order: order.id)
        }
        .buttonStyle(.borderedProminent)
    }
}
