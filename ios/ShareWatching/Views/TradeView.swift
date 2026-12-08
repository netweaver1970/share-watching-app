// SPDX-License-Identifier: Apache-2.0
// Trading on the iPhone and iPad: the Mac's order ticket and orders, through the same order desk
// (Core). A broker with an API takes the order; for a ticket broker you place it at the broker and
// record the execution; the practice broker fills against the app's quotes. Practice and real
// money are marked apart. Brokers are set up on the Mac; a broker that signs in through its web
// page (Saxo) signs in on this device by itself.
import ShareWatchingCore
import SwiftUI

/// The Trade page: a new order, and the orders placed.
struct TradeView: View {
    @Environment(PhoneModel.self) private var model
    @State private var ticket: TicketStart?

    var body: some View {
        let shown = model.data.brokerOrders.filter { !$0.hidden }
        List {
            if model.data.brokers.isEmpty {
                Section {
                    Text("Start with the practice broker to try the whole flow with practice money. Your banks and brokers are added on the Mac, under Settings → Brokers, and come here with the sync.")
                        .foregroundStyle(.secondary)
                    Button("Add Practice Broker") { model.desk.addBroker(kind: BrokerRegistry.practice) }
                } header: { Text("No broker set up yet") }
            } else {
                Section {
                    Button { ticket = TicketStart(instrument: nil, side: .buy) } label: {
                        Label("New Order", systemImage: "arrow.left.arrow.right")
                    }
                }
            }
            Section {
                if shown.isEmpty { Text("No orders yet.").foregroundStyle(.secondary) }
                ForEach(shown) { o in
                    NavigationLink { OrderDetailView(id: o.id) } label: { OrderRow(order: o) }
                }
            } header: {
                HStack {
                    Text("Orders")
                    Spacer()
                    if model.desk.orderTask != nil { ProgressView().controlSize(.mini) }
                }
            } footer: {
                Text("Orders are yours: check them before you confirm. Estimates use the tariffs set on the Mac. Not financial advice.")
            }
        }
        .navigationTitle("Trade")
        .toolbar {
            if !model.data.brokers.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Button { ticket = TicketStart(instrument: nil, side: .buy) } label: { Label("New Order", systemImage: "plus") }
                }
            }
        }
        .sheet(item: $ticket) { OrderTicketSheet(start: $0) }
        .refreshable { await model.desk.refreshOrders(force: true) }
    }
}

/// What a new order starts with.
struct TicketStart: Identifiable {
    var instrument: Instrument?
    var side: OrderSide
    var id: String { (instrument?.id ?? "") + side.rawValue }
}

struct OrderRow: View {
    var order: BrokerOrder
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 2) {
                Text(order.request.summary).lineLimit(2)
                Text([order.created.formatted(date: .abbreviated, time: .shortened), order.brokerName, order.practice ? "practice" : nil]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(order.status.label).foregroundStyle(Self.color(order.status))
                if let p = order.averagePrice {
                    Text("\(Fmt.quantity(order.filledQuantity)) @ \(Fmt.price(p))").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
    }

    static func color(_ s: OrderStatus) -> Color {
        switch s {
        case .filled: .green
        case .working, .partiallyFilled, .ticket: .blue
        case .rejected, .unknown: .red
        case .cancelled, .expired: .secondary
        }
    }
}

/// Practice money, a ticket you place yourself, or real money.
struct MoneyBadge: View {
    var caps: BrokerCapabilities
    var body: some View {
        let (text, color): (String, Color) = !caps.placesOrders ? ("YOU PLACE IT", .blue) : caps.practice ? ("PRACTICE MONEY", .orange) : ("REAL MONEY", .red)
        Text(text).font(.caption2.bold()).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color, in: Capsule())
    }
}

// MARK: the order ticket

struct OrderTicketSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let start: TicketStart

    @State private var brokerID: String?
    @State private var instrumentID: String?
    @State private var side: OrderSide = .buy
    @State private var quantity: Double = 0
    @State private var type: OrderType = .market
    @State private var limit: Double = 0
    @State private var duration: OrderDuration = .day
    @State private var isin = ""
    @State private var isinNote: (isin: String, note: String)?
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
    @State private var entryBars: (id: String, bars: [Bar])?
    @State private var why = ""
    @State private var changeMind = ""
    @State private var reviewMonths: Int? = 3
    @State private var placed: BrokerOrder?

    var config: BrokerConfiguration? { brokerID.flatMap(model.desk.brokerConfig) }
    var broker: (any Broker)? { brokerID.flatMap(model.broker) }
    var caps: BrokerCapabilities? { broker?.capabilities }
    var instrument: Instrument? { instrumentID.flatMap(model.instrument) ?? (start.instrument?.id == instrumentID ? start.instrument : nil) }
    var price: Double? { instrument.flatMap { model.quotes[$0.id]?.price } }
    var match: BrokerInstrument? { matches.first { $0.ref == matchRef } ?? matches.first }
    var orderPrice: Double? { type == .limit && limit > 0 ? limit : price }

    var body: some View {
        NavigationStack {
            Form {
                if let placed {
                    placedSection(placed)
                } else {
                    brokerSection
                    instrumentSection
                    orderSection
                    if let i = instrument, let c = config {
                        estimateSection(i, c)
                        entryCheckSection(i, c)
                        journalSection
                    }
                    resultSection
                }
            }
            .keyboardDoneButton()
            .navigationTitle(placed == nil ? "New Order" : "Order Sent")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if placed == nil {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(caps?.placesOrders == false ? "Prepare" : "Review") { reviewOrder() }
                            .disabled(request == nil || placing || model.desk.placingOrder)
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
                }
            }
            .onAppear(perform: setUp)
            .task(id: brokerID) { await loadAccounts() }
            .task(id: "\(brokerID ?? "")|\(instrumentID ?? "")|\(isin)") { await lookUp() }
            .task(id: "\(brokerID ?? "")|\(instrumentID ?? "")") { await fillISIN() }
            .task(id: instrumentID) {
                guard let i = instrument else { return }
                let bars = (try? await model.bars(for: i, interval: .d1)) ?? []
                if instrumentID == i.id { entryBars = (i.id, bars) }
            }
            .onChange(of: instrumentID) {
                isin = instrument.flatMap { model.data.costInfo(for: $0).isin } ?? ""
                check = nil
            }
            .onChange(of: type) {
                if type == .limit, limit == 0, let p = price { limit = (p * 100).rounded() / 100 }
                if type == .market { duration = .day }
            }
            .onChange(of: brokerID) {
                if let c = caps, !c.durations.contains(duration) { duration = c.durations.first ?? .day }
                if let c = caps, !c.orderTypes.contains(type) { type = c.orderTypes.first ?? .market }
                if let b = brokerID { model.data.activeBrokerID = b }
                check = nil
            }
            // A check or a refusal is about the order as it was: any change makes it stale.
            .onChange(of: "\(side)|\(quantity)|\(type)|\(limit)|\(duration)|\(isin)|\(accountID ?? "")|\(matchRef ?? "")") {
                check = nil
                error = nil
            }
            .confirmationDialog(confirmTitle, isPresented: $confirming, titleVisibility: .visible) {
                Button(caps?.placesOrders == false ? "Create Ticket" : (caps?.practice == true ? "Place Practice Order" : "Place Real Order"),
                       role: caps?.practice == false && caps?.placesOrders == true ? .destructive : nil) { Task { await place() } }
                Button("Cancel", role: .cancel) {}
            } message: { Text(confirmMessage) }
        }
    }

    // MARK: sections

    var brokerSection: some View {
        Section {
            Picker("Broker", selection: $brokerID) {
                ForEach(model.data.brokers) { Text($0.name).tag(Optional($0.id)) }
            }
            if let c = caps {
                LabeledContent("Money") { MoneyBadge(caps: c) }
            }
            if let id = brokerID, broker is any BrowserSignIn {
                SignInRow(title: "On this device", brokerID: id)
            }
            if accounts.count > 1 {
                Picker("Account", selection: $accountID) {
                    ForEach(accounts) { a in
                        Text(a.name + " · " + a.currency + (a.cash.map { " (cash \(Fmt.money($0, "")))" } ?? "")).tag(Optional(a.id))
                    }
                }
            }
            if let c = config, c.kind == BrokerRegistry.practice, let cash = model.desk.practiceCash(c) {
                LabeledContent("Practice cash") { Text(Fmt.money(cash, OrderDesk.practiceCurrency(c))).monospacedDigit() }
            }
        } footer: {
            if let c = caps, let name = config?.name {
                Text(!c.placesOrders ? "The app prepares the order; you place it at \(name) yourself."
                     : c.practice ? "Orders use practice money: nothing real is bought or sold." : "Orders go to \(name) with your money.")
            }
        }
    }

    var instrumentSection: some View {
        Section {
            Picker("Instrument", selection: $instrumentID) {
                Text("Choose…").tag(String?.none)
                ForEach(instruments) { i in Text("\(i.symbol) · \(i.name)").tag(Optional(i.id)) }
            }
            LabeledContent("ISIN") {
                TextField(caps?.needsISIN == true ? "Needed" : "Optional", text: $isin)
                    .multilineTextAlignment(.trailing).font(.body.monospaced())
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
            }
            if findingISIN {
                HStack { ProgressView(); Text("Looking up the ISIN…").foregroundStyle(.secondary) }.font(.caption)
            } else if let n = isinNote, n.isin == isin {
                Text(n.note).font(.caption).foregroundStyle(.secondary)
            } else if isin.isEmpty, instrument != nil, caps?.needsISIN == true {
                Text("Not found by your data provider: enter it (the fund's or broker's page shows it).").font(.caption).foregroundStyle(.secondary)
            }
            // Shown when the broker knows the instrument under its own name or listings, or can't find it.
            if looking || lookupError != nil || matches.count > 1 || matches.first.map({ $0.symbol != instrument?.symbol }) == true {
                if matches.isEmpty {
                    LabeledContent("At the broker") {
                        if looking { ProgressView() } else {
                            Text(lookupError ?? "No match yet").foregroundStyle(lookupError == nil ? Color.secondary : Color.orange)
                        }
                    }
                } else {
                    Picker("At the broker", selection: $matchRef) {
                        ForEach(matches) { m in
                            Text([m.symbol, m.name, m.exchange, m.currency].filter { !$0.isEmpty }.joined(separator: " · ")).tag(Optional(m.ref))
                        }
                    }
                    .pickerStyle(.navigationLink)
                }
            }
        }
    }

    var orderSection: some View {
        Section {
            Picker("Side", selection: $side) { ForEach(OrderSide.allCases) { Text($0.rawValue).tag($0) } }
                .pickerStyle(.segmented)
            LabeledContent("Units") {
                HStack {
                    if side == .sell, let c = config, let i = instrument {
                        let can = model.desk.sellable(i, broker: c, practice: caps?.practice ?? false)
                        Button("All (\(Fmt.quantity(can)))") { quantity = can }.buttonStyle(.borderless).disabled(can <= 0)
                    }
                    TextField("0", value: Binding.emptyWhenZero($quantity), format: .number)
                        .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(maxWidth: 120)
                }
            }
            Picker("Type", selection: $type) { ForEach(caps?.orderTypes ?? OrderType.allCases) { Text($0.label).tag($0) } }
                .pickerStyle(.segmented)
            if type == .limit {
                LabeledContent("Limit (\(instrument?.currency ?? ""))") {
                    TextField("0", value: Binding.emptyWhenZero($limit), format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                }
            }
            Picker("Valid", selection: $duration) { ForEach(caps?.durations ?? OrderDuration.allCases) { Text($0.label).tag($0) } }
                .disabled(type == .market)
        } footer: {
            if type == .market { Text("A market order is a day order.") }
        }
    }

    func estimateSection(_ i: Instrument, _ c: BrokerConfiguration) -> some View {
        Section("Estimate") {
            if let p = orderPrice, quantity > 0 {
                let cost = model.desk.estimate(i, side: side, quantity: quantity, price: p, broker: c)
                Text("About \(Fmt.money(quantity * p, i.currency)) at \(Fmt.price(p))" + (type == .market ? " (latest price)" : " (limit)"))
                    .monospacedDigit()
                Text("Fees about € \(Fmt.amount(cost.total - cost.spread))"
                     + " (commission \(cost.commission.map { "€ " + Fmt.amount($0) } ?? "unknown"), stock exchange tax € \(Fmt.amount(cost.tob))"
                     + (cost.fx.map { $0 > 0 ? ", currency € \(Fmt.amount($0))" : "" } ?? ", currency unknown") + ")"
                     + " · \(model.desk.tariff(for: c).name) tariff")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                ForEach(cost.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.orange) }
            } else if orderPrice == nil {
                Text("No price yet for \(i.symbol): pull down on a list to refresh.").foregroundStyle(.secondary)
            } else {
                Text("Enter a quantity.").foregroundStyle(.secondary)
            }
        }
    }

    /// Hours, spread, fees, where the price stands, the mix and your journal; the hours refreshed every minute.
    func entryCheckSection(_ i: Instrument, _ c: BrokerConfiguration) -> some View {
        Section {
            TimelineView(.periodic(from: .now, by: 60)) { ctx in
                let bars = entryBars?.id == i.id ? entryBars!.bars : []
                let check = model.desk.entryCheck(i, side: side, quantity: quantity, price: orderPrice, broker: c, bars: bars, now: ctx.date)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(check.lines, id: \.self) { l in
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(l.title)
                                Text(l.detail).font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: l.tone == .good ? "checkmark.circle" : l.tone == .caution ? "exclamationmark.triangle" : "info.circle")
                                .foregroundStyle(l.tone == .good ? Color.green : l.tone == .caution ? .orange : .secondary)
                        }
                    }
                    // The spread against what is usual, and a cheaper listing elsewhere (Trading).
                    ForEach(model.quality.warnings(i, amount: orderPrice.map { quantity * $0 }.flatMap { $0 > 0 ? $0 : nil }), id: \.self) { w in
                        Label {
                            Text(w)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
                        }
                    }
                    if entryBars?.id != i.id { Text("Loading the price history…").font(.caption).foregroundStyle(.secondary) }
                }
            }
            // Saxo has no daily allowance: the listings are compared once per instrument per session.
            .task(id: i.id) {
                if model.quality.checks[i.id] == nil, model.quality.canCheckListings() { await model.quality.checkListings(i) }
            }
        } header: { Text("Entry check") } footer: {
            Text("When and at what price you would trade, not whether the fund is good value. Holidays are not known. Not financial advice.")
        }
    }

    var journalSection: some View {
        Section {
            TextField("Why: the reason, in your own words", text: $why, axis: .vertical).lineLimit(1...4)
            TextField("What would make you change your mind", text: $changeMind, axis: .vertical).lineLimit(1...3)
            Picker("Look back in", selection: $reviewMonths) {
                Text("Don't ask").tag(Int?.none)
                ForEach(JournalEntry.reviewMonths, id: \.self) { Text("\($0) month\($0 == 1 ? "" : "s")").tag(Int?.some($0)) }
            }
        } header: { Text("Journal (optional)") } footer: {
            Text("Kept in the Journal with the order and the price, so you can look back later.")
        }
    }

    @ViewBuilder var resultSection: some View {
        Section {
            if let check {
                Label(check.ok ? "The broker's check passed" : "The broker's check found a problem",
                      systemImage: check.ok ? "checkmark.circle" : "exclamationmark.octagon")
                    .foregroundStyle(check.ok ? .green : .red)
                ForEach(check.messages, id: \.self) { Text($0).font(.callout) }
                if let f = check.fees { Text("Fees by the broker: \(Fmt.money(f, accountCurrency ?? ""))").font(.callout) }
                if let e = check.estimatedCash { Text("Cash needed by the broker: \(Fmt.money(e, accountCurrency ?? ""))").font(.callout) }
            }
            if let error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
            }
            Button { Task { await runCheck() } } label: {
                HStack { Text("Check with the Broker"); if checking { Spacer(); ProgressView() } }
            }
            .disabled(request == nil || checking || placing)
            Button { reviewOrder() } label: {
                HStack {
                    Text(caps?.placesOrders == false ? "Prepare Ticket…" : "Review Order…").bold()
                    if placing { Spacer(); ProgressView() }
                }
            }
            .tint(caps?.practice == false && caps?.placesOrders == true ? .red : .accentColor)
            .disabled(request == nil || placing || model.desk.placingOrder)
        }
    }

    func placedSection(_ o: BrokerOrder) -> some View {
        let now = model.data.brokerOrders.first { $0.id == o.id } ?? o
        return Section {
            OrderRow(order: now)
            if let m = now.message { Text(m).font(.callout) }
            NavigationLink("Open the Order") { OrderDetailView(id: o.id) }
        } footer: {
            Text(now.status == .ticket ? "Place it at \(now.brokerName) now: the order shows what to enter. Then record the execution."
                 : "Follow it under Trade.")
        }
    }

    // MARK: the order

    var instruments: [Instrument] {
        var list = model.knownInstruments
        if let i = start.instrument, !list.contains(where: { $0.id == i.id }) { list.insert(i, at: 0) }
        return list
    }

    var request: OrderRequest? {
        guard let i = instrument, quantity > 0, let m = match else { return nil }
        var fees: Double?
        if let c = config, let p = orderPrice {
            let cost = model.desk.estimate(i, side: side, quantity: quantity, price: p, broker: c)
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
        if let p = r.limitPrice ?? price { lines.append("About \(Fmt.money(r.quantity * p, i.currency)), fees about € \(Fmt.amount(r.estimatedFees ?? 0)).") }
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

    func setUp() {
        guard brokerID == nil else { return }
        brokerID = model.desk.activeBroker?.id
        side = start.side
        instrumentID = start.instrument?.id
        if let i = instrument { isin = model.data.costInfo(for: i).isin ?? "" }
    }

    /// Fills in the instrument's ISIN when the field is empty, for a broker that finds instruments by it.
    func fillISIN() async {
        isinNote = nil
        guard let i = instrument, isin.isEmpty, caps?.needsISIN == true else { return }
        findingISIN = true
        defer { findingISIN = false }
        let r = await model.findISIN(i)
        guard !Task.isCancelled, instrumentID == i.id, isin.isEmpty, let r else { return }
        isin = r.isin
        if let n = r.note { isinNote = (r.isin, n) }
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
            try model.desk.validate(r, broker: c, capabilities: b.capabilities)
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
            try model.desk.validate(r, broker: c, capabilities: b.capabilities)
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
            let o = try await model.desk.place(r, via: c)
            let reason = why.trimmingCharacters(in: .whitespacesAndNewlines)
            if !reason.isEmpty {
                model.data.journal.insert(JournalEntry(kind: r.side == .buy ? .buy : .sell, instrument: r.instrument,
                                                       price: r.limitPrice ?? price, why: reason,
                                                       changeMind: changeMind.trimmingCharacters(in: .whitespacesAndNewlines),
                                                       reviewDate: JournalEntry.reviewDate(months: reviewMonths), orderID: o.id), at: 0)
            }
            placed = o
        } catch {
            // An order kept although its answer went wrong: show it, and don't invite sending it again.
            if let kept = model.data.brokerOrders.first(where: { !before.contains($0.id) }), kept.status == .unknown {
                placed = kept
            }
            let message = error.localizedDescription
            Task { @MainActor in self.error = message }
        }
    }
}

extension Binding where Value == Double? {
    /// An empty field for 0, so typing doesn't start after a "0".
    static func emptyWhenZero(_ b: Binding<Double>) -> Binding<Double?> {
        Binding(get: { b.wrappedValue == 0 ? nil : b.wrappedValue }, set: { b.wrappedValue = $0 ?? 0 })
    }
}

// MARK: one order

struct OrderDetailView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var id: UUID
    @State private var fillQty: Double = 0
    @State private var fillPrice: Double = 0
    @State private var fillFees: Double = 0
    @State private var fillDate = Date.now
    @State private var busy = false
    @State private var error: String?
    @State private var confirmCancel = false
    @State private var copied = false

    var body: some View {
        if let order = model.data.brokerOrders.first(where: { $0.id == id }) {
            content(order)
        } else {
            ContentUnavailableView("Order removed", systemImage: "questionmark.circle")
        }
    }

    func content(_ order: BrokerOrder) -> some View {
        List {
            Section {
                LabeledContent("Status") { Text(order.status.label).bold().foregroundStyle(OrderRow.color(order.status)) }
                LabeledContent("Broker", value: order.brokerName + (order.practice ? " (practice money)" : ""))
                if let b = order.brokerOrderID { LabeledContent("Broker's order", value: b) }
                LabeledContent("Valid", value: order.request.duration.label)
                LabeledContent("Placed", value: order.created.formatted(date: .abbreviated, time: .shortened))
                if let m = order.message { Text(m).font(.callout) }
                if order.status.isOpen, order.status != .ticket, !model.desk.follows(order) {
                    Text("Followed by the device that placed it: its fills are booked there.").font(.callout).foregroundStyle(.secondary)
                }
            } header: { Text(order.request.summary) }
            if !order.fills.isEmpty {
                Section("Executed") {
                    ForEach(Array(order.fills.enumerated()), id: \.offset) { _, f in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Fmt.quantity(f.quantity)) at \(Fmt.price(f.price)) \(order.request.instrument.currency), fees € \(Fmt.amount(f.fees))")
                                .monospacedDigit()
                            Text(f.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if !order.tradeIDs.isEmpty {
                        Text("Booked in the Portfolio (\(order.tradeIDs.count) trade\(order.tradeIDs.count == 1 ? "" : "s")).").foregroundStyle(.secondary)
                    }
                }
            }
            // A ticket (or one partly recorded) is completed by hand; a removed broker's too.
            if order.status == .ticket || order.status == .unknown
                || (order.status == .partiallyFilled && model.broker(order.brokerID)?.capabilities.placesOrders != true) {
                ticketSections(order)
            }
            Section {
                if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
                if order.status.isOpen {
                    Button(order.status == .ticket ? "Not Placed" : "Cancel Order", role: .destructive) { confirmCancel = true }
                        .disabled(busy)
                } else {
                    Button("Remove from List") { model.desk.removeOrder(order.id); dismiss() }
                }
            } footer: {
                if !order.status.isOpen { Text("The trades it booked stay in the Portfolio.") }
            }
        }
        .keyboardDoneButton()
        .navigationTitle(order.request.instrument.symbol)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.desk.refreshOrders(force: true) }
        .confirmationDialog(order.status == .ticket ? "Mark the ticket as not placed?" : "Cancel \(order.request.summary)?",
                            isPresented: $confirmCancel, titleVisibility: .visible) {
            Button(order.status == .ticket ? "Mark Not Placed" : "Cancel Order", role: .destructive) {
                Task {
                    busy = true
                    defer { busy = false }
                    do { try await model.desk.cancelOrder(order.id) } catch { self.error = error.localizedDescription }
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

    @ViewBuilder func ticketSections(_ order: BrokerOrder) -> some View {
        if let b = model.broker(order.brokerID), let t = b.ticket(order.request) {
            Section {
                ForEach(t.lines, id: \.self) { l in
                    LabeledContent(l.label) { Text(l.value).textSelection(.enabled).monospacedDigit() }
                }
                ForEach(t.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                Button(copied ? "Copied" : "Copy Details") {
                    UIPasteboard.general.string = t.text
                    copied = true
                }
                if let u = t.url { Link("Open \(order.brokerName)", destination: u) }
            } header: { Text("Place it at \(order.brokerName)") }
        }
        Section {
            number("Units", $fillQty)
            number("Price (\(order.request.instrument.currency))", $fillPrice)
            number("Fees (€)", $fillFees)
            DatePicker("When", selection: $fillDate)
            Button("Record Execution") {
                let left = order.request.quantity - order.filledQuantity
                guard fillQty > 0, fillQty <= left + 1e-9, fillPrice > 0, fillFees >= 0 else {
                    error = "Enter up to \(Fmt.quantity(left)) units, a price above 0 and fees of 0 or more."
                    return
                }
                error = nil
                model.desk.recordFill(OrderFill(date: fillDate, quantity: fillQty, price: fillPrice, fees: fillFees), order: order.id)
            }
            .bold()
        } header: { Text("When it has executed") } footer: {
            Text("Enter what the broker's note says.")
        }
    }

    func number(_ title: String, _ value: Binding<Double>) -> some View {
        LabeledContent(title) {
            TextField(title, value: value, format: .number).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
        }
    }
}
